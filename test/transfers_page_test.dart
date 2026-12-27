import 'dart:io';

import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/import_queue.dart';
import 'package:audiosubs_reader/library.dart';
import 'package:audiosubs_reader/remote_library.dart';
import 'package:audiosubs_reader/transfer_queue.dart';
import 'package:audiosubs_reader/transfers_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'server_fixtures.dart';

class SampleLibrary extends ChangeNotifier implements RemoteLibrary {
  @override
  final servers = const [
    RemoteServerConfig(
      id: 'demo',
      name: 'Home library',
      baseUrl: 'https://example.invalid',
      token: 'sample',
      serverId: 'local',
      allowHttp: false,
    ),
  ];
  @override
  List<RemoteBookEntry> cachedBooks(String serverId) => [
    const RemoteBookEntry(
      id: 'sea',
      title: 'Treasure Island',
      author: 'Stevenson',
      revision: 'a',
      sha256: 'a',
      packageBytes: 409600000,
      expandedBytes: 500000000,
    ),
  ];
  @override
  bool canUpload(RemoteServerConfig server) => true;
  @override
  RemoteDownloadStatus? get download => null;
  @override
  Future<List<RemoteBookEntry>> refresh(
    RemoteServerConfig server, {
    bool Function()? current,
  }) async => cachedBooks(server.id);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _CapturingQueue extends TransferQueue {
  _CapturingQueue(super.library);
  final ids = <String>[];
  @override
  bool get available => true;
  @override
  Future<int> enqueue(String key, Iterable<ReaderBook> books) async {
    ids.addAll(books.map((b) => b.id));
    return ids.length;
  }
}

void main() {
  for (final width in [320.0, 760.0, 1240.0]) {
    testWidgets('check missing books, select and open the queue at $width', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 800);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final library = BookLibrary(Directory.systemTemp);
      final q = _CapturingQueue(library),
          imports = ImportQueue(library),
          remote = SampleLibrary();
      addTearDown(q.dispose);
      addTearDown(imports.dispose);
      addTearDown(remote.dispose);
      final local = [
        for (final id in ['oak', 'sea', 'alice'])
          ReaderBook.fromJson(serverManifest(id: id, title: 'Book $id'), id),
      ];
      await tester.pumpWidget(
        MaterialApp(
          home: TransfersPage(
            queue: q,
            imports: imports,
            remote: remote,
            openImports: () async {},
            openDownloads: () async {},
            connect: () async {},
            locals: () => local,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final action = find.text('Select missing (2)');
      await tester.ensureVisible(action);
      await tester.pumpAndSettle();
      await tester.tap(action);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Queue 2 for Home library'));
      await tester.pumpAndSettle();
      expect(q.ids, ['oak', 'alice']);
      expect(find.text('Upload queue'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
