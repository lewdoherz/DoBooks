import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

import 'book.dart';
import 'library.dart';
import 'package_bounds.dart';

/// ZIP member names are lookup keys only. Never unpack EPUB-provided paths
/// onto the host filesystem or follow references outside this container.
class _Epub {
  final Directory dir;
  final Map<String, ZipFile> members = {};
  final Map<String, File> opened = {};
  final Map<String, String> paths = {};
  final Map<String, File> images = {};
  final blocks = <Map<String, dynamic>>[];
  final Map<String, String> labels = {};
  var chapter = '';
  int textBytes = 0;
  _Epub(this.dir);

  String? resolve(String base, String? raw) {
    if (raw == null || raw.isEmpty) return null;
    final uri = Uri.tryParse(raw);
    if (uri == null ||
        uri.hasScheme ||
        uri.hasAuthority ||
        uri.path.startsWith('/')) {
      return null;
    }
    if (uri.path.isEmpty) return base;
    final relative = Uri.decodeComponent(uri.path);
    final path = p.posix.normalize(
      p.posix.join(p.posix.dirname(base), relative),
    );
    if (path == '..' ||
        path.startsWith('../') ||
        path.startsWith('/') ||
        path.contains('\\')) {
      return null;
    }
    return path;
  }

  File member(String name) => opened.putIfAbsent(name, () {
    final zip = members[name];
    if (zip == null) {
      throw const FormatException('An EPUB resource is missing.');
    }
    final target = File(p.join(dir.path, 'entry-${opened.length}'));
    unpackChecked(zip, target, File(p.join(dir.path, 'cancel')));
    return target;
  });
  String text(String name) {
    final doc = member(name);
    final count = doc.lengthSync();
    textBytes += count;
    if (count > 12 * 1024 * 1024 || textBytes > 48 * 1024 * 1024) {
      throw const FormatException('EPUB text is too large.');
    }
    return doc.readAsStringSync(encoding: utf8);
  }

  XmlDocument xml(String name) {
    final data = text(name);
    if (data.contains('<!ENTITY')) {
      throw const FormatException('Unsupported EPUB entities.');
    }
    return XmlDocument.parse(data);
  }

  String? image(String? key) {
    if (key == null || !members.containsKey(key)) return null;
    final ext = p.posix.extension(key).toLowerCase();
    if (!const ['.png', '.jpg', '.jpeg', '.webp', '.gif'].contains(ext)) {
      return null;
    }
    return paths.putIfAbsent(key, () {
      final path = 'images/${images.length}$ext';
      images[path] = member(key);
      return path;
    });
  }

  void block(String kind, List<Map<String, dynamic>> runs, {String? image}) {
    if (blocks.length >= 150000) {
      throw const FormatException('Too many paragraphs.');
    }
    blocks.add({
      'id': 'b${blocks.length}',
      'chapter': chapter,
      'kind': kind,
      'runs': runs,
      'image': ?image,
    });
  }

  void readPage(String path, int index) {
    final page = html.parse(text(path));
    final body = page.body;
    if (body == null) return;
    final title = body.querySelector('h1,h2,h3')?.text.trim();
    chapter =
        labels[path] ??
        (title != null && title.isNotEmpty ? title : 'Chapter $index');
    var runs = <Map<String, dynamic>>[];
    String kind = 'p';
    bool space = false;
    void flush() {
      if (runs.isNotEmpty) {
        if (kind == 'h1' || (kind == 'h2' && chapter.startsWith('Chapter '))) {
          chapter = runs.map((r) => r['text']).join();
        }
        block(kind, runs);
        runs = [];
      }
      space = false;
    }

    void visit(Node node, int style, int depth) {
      if (depth > 160) {
        throw const FormatException('EPUB markup is too deeply nested.');
      }
      if (node is Text) {
        final raw = node.data.replaceAll(RegExp(r'\s+'), ' ');
        if (raw.isEmpty) return;
        final part = raw.trim();
        if (part.isNotEmpty) {
          runs.add({
            'text':
                (runs.isNotEmpty && (space || raw.startsWith(' ')) ? ' ' : '') +
                part,
            if (style & 1 != 0) 'bold': true,
            if (style & 2 != 0) 'italic': true,
            if (style & 4 != 0) 'underline': true,
            if (style & 8 != 0) 'monospace': true,
            if (style & 16 != 0) 'strike': true,
          });
        }
        space = raw.endsWith(' ');
        return;
      }
      if (node is! Element) return;
      final tag = node.localName;
      // Interpret only text attributes. No style sheets, URLs or font loads.
      final css = <String, String>{};
      for (final entry in (node.attributes['style'] ?? '').toLowerCase().split(
        ';',
      )) {
        final sep = entry.indexOf(':');
        if (sep < 1) continue;
        css[entry.substring(0, sep).trim()] = entry
            .substring(sep + 1)
            .replaceAll('!important', '')
            .trim();
      }
      if (css['display'] == 'none' || css['visibility'] == 'hidden') return;
      if (const {
            'script',
            'style',
            'noscript',
            'nav',
            'iframe',
            'object',
            'template',
          }.contains(tag) ||
          node.attributes.containsKey('hidden') ||
          node.attributes['aria-hidden'] == 'true') {
        return;
      }
      final anchor = node.id;
      if (anchor.isNotEmpty && labels.containsKey('$path#$anchor')) {
        flush();
        chapter = labels['$path#$anchor']!;
      }
      if (tag == 'img' || tag == 'image') {
        final href =
            node.attributes['src'] ??
            node.attributes['href'] ??
            node.attributes['xlink:href'] ??
            node.attributes.entries
                .where((e) => e.key.toString().endsWith(':href'))
                .firstOrNull
                ?.value;
        final asset = image(resolve(path, href));
        if (asset != null) {
          flush();
          block('image', [], image: asset);
        }
        return;
      }
      if (tag == 'br') {
        flush();
        return;
      }
      final previous = kind;
      final line = const {
        'h1',
        'h2',
        'h3',
        'h4',
        'h5',
        'h6',
        'div',
        'section',
        'article',
        'p',
        'blockquote',
        'li',
        'pre',
        'figcaption',
        'tr',
        'td',
        'th',
        'dt',
        'dd',
      }.contains(tag);
      if (line) {
        flush();
        if (const {'h1', 'h2', 'h3', 'li', 'blockquote'}.contains(tag)) {
          kind = tag!;
        } else if (previous != 'li' && previous != 'blockquote') {
          kind = 'p';
        }
      }
      var next =
          style |
          switch (tag) {
            'b' || 'strong' => 1,
            'i' || 'em' || 'cite' || 'var' || 'dfn' => 2,
            'u' || 'ins' => 4,
            'code' || 'tt' || 'kbd' || 'samp' || 'pre' => 8,
            's' || 'strike' || 'del' => 16,
            _ => 0,
          };
      final weight = css['font-weight'] ?? '';
      if (weight == 'bold' ||
          weight == 'bolder' ||
          (int.tryParse(weight) ?? 0) >= 600) {
        next |= 1;
      }
      if (weight == 'normal' || weight == '400') next &= ~1;
      if ({'italic', 'oblique'}.contains(css['font-style'])) next |= 2;
      if (css['font-style'] == 'normal') next &= ~2;
      final lines = css['text-decoration-line'] ?? css['text-decoration'] ?? '';
      if (lines.contains('underline')) next |= 4;
      if (lines.contains('line-through')) next |= 16;
      if (css['font-family']?.contains('monospace') == true) next |= 8;
      for (final child in node.nodes) {
        visit(child, next, depth + 1);
      }
      if (line) {
        flush();
        kind = previous;
      }
    }

    visit(body, 0, 0);
    flush();
  }
}

Future<
  ({
    String title,
    String author,
    List<Map<String, dynamic>> blocks,
    Map<String, File> images,
  })
>
parseEpub(File file, Directory staging) async {
  await boundPackageDirectory(file);
  final input = InputFileStream(file.path);
  final book = _Epub(staging);
  try {
    final all = ZipDirectory()..read(input);
    int size = 0;
    if (all.fileHeaders.length > 20000) {
      throw const FormatException('Too many EPUB resources.');
    }
    for (final entry in all.fileHeaders) {
      final zip = entry.file!;
      final name = entry.filename;
      if (name.endsWith('/')) continue;
      safeBookPath(name);
      size += zip.uncompressedSize;
      if (book.members.containsKey(name) ||
          zip.filename != name ||
          zip.uncompressedSize != entry.uncompressedSize ||
          zip.crc32 != entry.crc32 ||
          zip.uncompressedSize < 0 ||
          zip.uncompressedSize > 32 * 1024 * 1024 ||
          size > 512 * 1024 * 1024 ||
          ![
            CompressionType.none,
            CompressionType.deflate,
          ].contains(zip.compressionMethod) ||
          zip.flags & 1 != 0) {
        throw const FormatException(
          'This EPUB contains invalid, encrypted or oversized resources.',
        );
      }
      book.members[name] = zip;
    }
    final container = book.xml('META-INF/container.xml');
    Iterable<XmlElement> elements(XmlNode doc, String name) =>
        doc.findAllElements(name, namespaceUri: '*');
    final root = elements(
      container,
      'rootfile',
    ).firstOrNull?.getAttribute('full-path');
    if (root == null) throw const FormatException('Missing EPUB package.');
    final opf = book.xml(root);
    final title = elements(opf, 'title').firstOrNull?.innerText ?? '';
    final author = elements(opf, 'creator').map((e) => e.innerText).join(', ');
    final items = <String, String>{};
    String? cover, nav, ncx;
    for (final e in elements(opf, 'item')) {
      final id = e.getAttribute('id');
      final path = book.resolve(root, e.getAttribute('href'));
      if (id == null || path == null) continue;
      items[id] = path;
      final props = (e.getAttribute('properties') ?? '').split(RegExp(r'\s+'));
      if (props.contains('cover-image')) cover = path;
      if (props.contains('nav')) nav = path;
      if (e.getAttribute('media-type') == 'application/x-dtbncx+xml') {
        ncx = path;
      }
    }
    final legacy = elements(
      opf,
      'meta',
    ).where((e) => e.getAttribute('name') == 'cover').firstOrNull;
    cover ??= items[legacy?.getAttribute('content')];
    void label(String base, String? href, String? title) {
      final path = book.resolve(base, href);
      if (path == null || title == null || title.trim().isEmpty) return;
      final fragment = Uri.tryParse(href!)?.fragment ?? '';
      book.labels.putIfAbsent(path, () => title.trim());
      if (fragment.isNotEmpty) book.labels['$path#$fragment'] = title.trim();
    }

    if (nav != null && book.members.containsKey(nav)) {
      final page = html.parse(book.text(nav));
      for (final a in page.querySelectorAll('nav a')) {
        label(nav, a.attributes['href'], a.text);
      }
    } else if (ncx != null && book.members.containsKey(ncx)) {
      for (final point in elements(book.xml(ncx), 'navPoint')) {
        label(
          ncx,
          elements(point, 'content').firstOrNull?.getAttribute('src'),
          elements(point, 'text').firstOrNull?.innerText,
        );
      }
    }
    final jacket = book.image(cover);
    var count = 0;
    for (final e in elements(opf, 'itemref')) {
      final path = items[e.getAttribute('idref')];
      if (path == nav && path != null) continue;
      if (path == null) {
        throw const FormatException('The EPUB reading order is incomplete.');
      }
      book.readPage(path, ++count);
    }
    if (!book.blocks.any((b) => b['kind'] != 'image')) {
      throw const FormatException(
        'Choose an unprotected EPUB with readable text.',
      );
    }
    if (jacket != null && book.blocks.first['image'] != jacket) {
      book.blocks.insert(0, {
        'id': 'cover',
        'chapter': 'Cover',
        'kind': 'image',
        'image': jacket,
        'runs': <dynamic>[],
      });
    }
    return (
      title: title,
      author: author,
      blocks: book.blocks,
      images: book.images,
    );
  } on FormatException {
    rethrow;
  } on FileSystemException {
    rethrow;
  } catch (_) {
    throw const FormatException(
      'Could not open this EPUB. Choose an unprotected, reflowable book.',
    );
  } finally {
    input.closeSync();
  }
}
