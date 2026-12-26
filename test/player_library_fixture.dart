import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/library.dart';

import 'server_fixtures.dart';

class PlayerLibrary extends BookLibrary {
  PlayerLibrary(super.root);
  @override
  Future<List<ReaderBook>> books() async => [
    for (final name in ['first', 'second'])
      ReaderBook.fromJson(
        serverManifest(id: name, title: 'Book $name')
          ..['tracks'][0]['durationMs'] = 10000,
        root.path,
      ),
  ];
  @override
  Future<String?> mostRecent(List<ReaderBook> books) async => 'first';
}
