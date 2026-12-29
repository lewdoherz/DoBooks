import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'remote_media.dart';
import 'remote_models.dart';

class RemoteUpload {
  final HttpClient client = RemoteTransport.client();
  final void Function() notify;
  final RemoteServerConfig server;
  final File file;
  RemoteUpload(this.server, this.file, this.notify);

  String phase = 'Checking book';
  String? digestSent;
  int total = 0, sent = 0;
  bool committing = false, cancelled = false;

  void cancel() {
    if (committing || cancelled) return;
    cancelled = true;
    client.close(force: true);
    notify();
  }

  void _check() {
    if (cancelled) {
      throw const RemoteLibraryException(
        'upload-cancelled',
        'Upload cancelled. Nothing was added to the library.',
      );
    }
  }

  Future<Map<String, dynamic>> _call(
    String method,
    String digest, {
    int? end,
  }) async {
    _check();
    final response = await RemoteTransport.request(
      client,
      server,
      ['v1', 'uploads', digest],
      method: method,
      headers: {
        'x-dobooks-size': '$total',
        if (end != null) 'x-dobooks-offset': '$sent',
      },
      timeout: const Duration(minutes: 4),
      data: end == null ? null : file.openRead(sent, end),
      size: end == null ? null : end - sent,
    );
    if (response.statusCode != 200) {
      final reason = switch (response.statusCode) {
        404 =>
          'Uploads are disabled. Enable uploads on the library server first.',
        409 => 'The book ID or upload position conflicts with the library. Refresh and retry. Existing editions stay unchanged.',
        413 => 'The book exceeds the upload size limit.',
        422 => 'The server rejected this book. Check the .abook package and try again.',
        423 => 'Another upload is active. Wait for it to finish and retry.',
        507 => switch (response.headers.value('x-dobooks-limit')) {
          'metadata' => 'The server catalog has reached its index limit. Free catalog space and retry this upload.',
          'books' => 'The server has reached its book count limit. Free a slot and retry this upload.',
          'cache' => 'The server library cache is full. Free cache space and retry this upload.',
          _ =>
            'The server needs more disk space before it can accept this book.',
        },
        _ => null,
      };
      if (reason != null) {
        throw RemoteLibraryException(
          response.statusCode == 423 ? 'busy' : 'upload',
          reason,
        );
      }
      throw remoteHttpFailure(response.statusCode);
    }
    return RemoteTransport.readJson(response, 4096);
  }

  Future<bool> send() async {
    if (p.extension(file.path).toLowerCase() != '.abook') {
      throw const RemoteLibraryException(
        'upload',
        'Choose a prepared .abook file.',
      );
    }
    final stat = await file.stat();
    total = stat.size;
    if (stat.type != FileSystemEntityType.file ||
        total <= 0 ||
        total > 8 * 1024 * 1024 * 1024) {
      throw const RemoteLibraryException(
        'upload',
        'Choose a readable book up to 8 GiB.',
      );
    }
    final digest =
        (await sha256
                .bind(
                  file.openRead().map((block) {
                    _check();
                    return block;
                  }),
                )
                .first)
            .toString();
    digestSent = digest;
    final state = await _call('GET', digest);
    if (state['published'] == true) return false;
    final offset = state['offset'];
    if (offset is! int || offset < 0 || offset > total) {
      throw const FormatException();
    }
    sent = offset;
    phase = 'Uploading';
    notify();
    while (sent < total) {
      final end = min(total, sent + 4 * 1024 * 1024);
      final result = await _call('PUT', digest, end: end);
      if (result['offset'] != end) throw const FormatException();
      sent = end;
      notify();
    }
    _check();
    committing = true;
    phase = 'Verifying and adding book';
    notify();
    final result = await _call('POST', digest);
    if (result['published'] != true || result['revision'] != digest) {
      throw const FormatException();
    }
    return true;
  }
}
