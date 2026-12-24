import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../lib/branding.dart';
import '../../lib/server/library_server.dart';

const _help =
    '''$appName read-only personal library server

Usage: library_server --library DIRECTORY --config DIRECTORY [options]

  --bind IP             Explicit interface IP (default 127.0.0.1)
  --port PORT           TCP port (default 8765; 0 selects an available port)
  --name NAME           Public library name (default $defaultLibraryName)
  --allow-lan-http      Consent to plaintext HTTP on a trusted personal LAN
  --tls-cert FILE       PEM certificate chain trusted by clients
  --tls-key FILE        PEM private key; requires --tls-cert
  --pair-file NAME.json Generate a one-use, two-minute pairing code in a NEW
                        owner-only CONFIG/private/NAME.json; never stdout
  --allow-uploads       Allow paired devices to add validated books to private storage
  --sync-progress       Share per-edition positions among paired devices
  --invite-inbox        Accept local invite requests in the private directory
                        when running unattended behind an HTTPS proxy
  --revoke-clients      Revoke all paired devices before accepting requests
  --help                Show this help without starting a listener

Only top-level .abook files are indexed. Source files are never changed.
Config must be separate from the source directory. Cached extracted snapshots
and hashed client credentials live in its owner-only private directory.
Snapshots are session-scoped and rebuilt after restart; identity and clients persist.
Default limits: 64 GiB/package and expanded book, 128 GiB shared snapshot cache,
100,000 entries/package, 10,000 packages, 64 MiB total catalog manifests.
Defaults are loopback only. LAN binding is an explicit owner action. TLS uses
normal certificate validation; no certificate bypass or firewall changes.

While running, owner stdin commands are:
  pair NAME.json        Write a fresh code to a new private pairing file
  revoke                Revoke all clients and invalidate the active code
  refresh               Refresh the bounded catalog
  stop                  Stop and clean up the owned cache

Pairing files are deleted when their code expires or the server stops. Read
and share the code privately with the intended device; never publish the file.
No token, code, Authorization header or certificate key is printed.
''';

Future<void> main(List<String> arguments) async {
  if (arguments.contains('--help')) {
    stdout.write(_help);
    return;
  }
  final values = <String, String>{};
  final switches = <String>{};
  const flags = {
    '--allow-lan-http',
    '--revoke-clients',
    '--invite-inbox',
    '--sync-progress',
    '--allow-uploads',
  };
  const options = {
    '--library',
    '--config',
    '--bind',
    '--port',
    '--name',
    '--tls-cert',
    '--tls-key',
    '--pair-file',
  };
  try {
    for (var i = 0; i < arguments.length; i++) {
      final argument = arguments[i];
      if (flags.contains(argument)) {
        if (!switches.add(argument)) throw const FormatException();
      } else if (options.contains(argument) &&
          i + 1 < arguments.length &&
          !arguments[i + 1].startsWith('--')) {
        if (values.containsKey(argument)) throw const FormatException();
        values[argument] = arguments[++i];
      } else {
        throw const FormatException();
      }
    }
    if (values['--library'] == null || values['--config'] == null) {
      throw const FormatException();
    }
    final port = int.tryParse(values['--port'] ?? '8765');
    if (port == null) throw const FormatException();
    final server = await LibraryServer.start(
      LibraryServerOptions(
        libraryDirectory: Directory(values['--library']!),
        configurationDirectory: Directory(values['--config']!),
        bindAddress: values['--bind'] ?? '127.0.0.1',
        port: port,
        name: values['--name'] ?? defaultLibraryName,
        allowLanHttp: switches.contains('--allow-lan-http'),
        syncProgress: switches.contains('--sync-progress'),
        allowUploads: switches.contains('--allow-uploads'),
        revokeClientsOnStart: switches.contains('--revoke-clients'),
        certificatePath: values['--tls-cert'],
        privateKeyPath: values['--tls-key'],
      ),
    );
    final files = <File, Timer>{};
    Future<void> pair(String filename) async {
      final code = server.generatePairingCode();
      final file = await server.writePairingFile(filename, code);
      final timer = Timer(code.expiresAt.difference(DateTime.now()), () async {
        files.remove(file);
        try {
          if (await file.exists()) await file.delete();
        } catch (_) {}
      });
      files[file] = timer;
      stdout.writeln(
        'Pairing file created in the private config directory; expires in two minutes.',
      );
    }

    final done = Completer<void>();
    Future<void> owner = Future<void>.value();
    Timer? inbox;
    var polling = false;
    Future<void> checkInbox() async {
      if (polling || done.isCompleted) return;
      polling = true;
      try {
        await for (final entry in server.privateDirectory.list(
          followLinks: false,
        )) {
          if (entry is! File) continue;
          final name = entry.uri.pathSegments.last;
          if (!RegExp(r'^invite-[a-f0-9]{32}\.request$').hasMatch(name)) {
            continue;
          }
          final age = DateTime.now().difference(await entry.lastModified());
          await entry.delete();
          if (done.isCompleted ||
              age.isNegative ||
              age > const Duration(seconds: 30)) {
            continue;
          }
          final filename = name.replaceFirst('.request', '.json');
          owner = owner
              .then((_) async {
                if (!done.isCompleted) await pair(filename);
              })
              .catchError((Object _) {
                stderr.writeln('Could not issue the requested invite.');
              });
          await owner;
          break;
        }
      } on FileSystemException {
        stderr.writeln('Could not check the private invite directory.');
      } finally {
        polling = false;
      }
    }

    StreamSubscription<ProcessSignal>? sigint, sigterm;
    StreamSubscription<String>? commands;
    try {
      if (values['--pair-file'] != null) await pair(values['--pair-file']!);
      if (switches.contains('--invite-inbox')) {
        inbox = Timer.periodic(const Duration(seconds: 1), (_) => checkInbox());
      }
      final address = server.boundAddress.contains(':')
          ? '[${server.boundAddress}]'
          : server.boundAddress;
      stdout.writeln(
        'Listening on ${server.usesTls ? 'https' : 'http'}://$address:${server.port}',
      );
      stdout.writeln('Owner commands: pair NAME.json, revoke, refresh, stop.');
      if (server.warnings.isNotEmpty) {
        stdout.writeln(
          '${server.warnings.length} catalog warning(s); review the authenticated catalog.',
        );
      }
      void stop() {
        if (!done.isCompleted) done.complete();
      }

      sigint = ProcessSignal.sigint.watch().listen((_) => stop());
      if (!Platform.isWindows) {
        sigterm = ProcessSignal.sigterm.watch().listen((_) => stop());
      }
      // Serialize commands so revocation/pairing persistence cannot race owner actions.
      commands = stdin
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(
            (line) {
              owner = owner.then((_) async {
                if (done.isCompleted) return;
                try {
                  if (line == 'stop') {
                    stop();
                  } else if (line == 'revoke') {
                    await server.revokeAllClients();
                    for (final file in files.keys.toList()) {
                      files.remove(file)?.cancel();
                      if (await file.exists()) await file.delete();
                    }
                    stdout.writeln('All clients revoked.');
                  } else if (line == 'refresh') {
                    await server.refresh();
                    stdout.writeln('Catalog refreshed.');
                  } else if (line.startsWith('pair ')) {
                    await pair(line.substring(5).trim());
                  } else {
                    stdout.writeln(
                      'Unknown owner command. Use pair NAME.json, revoke, refresh, stop.',
                    );
                  }
                } catch (_) {
                  stderr.writeln(
                    'Owner command failed; check private configuration and permissions.',
                  );
                }
              });
            },
            onError: (Object _) {
              stderr.writeln('Owner input is unavailable; stop with Ctrl+C.');
            },
          );
      await done.future;
      await owner;
    } finally {
      inbox?.cancel();
      await commands?.cancel();
      await sigint?.cancel();
      await sigterm?.cancel();
      for (final entry in files.entries) {
        entry.value.cancel();
        try {
          if (await entry.key.exists()) await entry.key.delete();
        } catch (_) {}
      }
      await server.stop();
    }
  } on FormatException {
    stderr.writeln('Invalid server arguments or configuration. Use --help.');
    exitCode = 64;
  } catch (_) {
    stderr.writeln(
      'Server failed. Check source/config access, bind/port and TLS files.',
    );
    exitCode = 1;
  }
}
