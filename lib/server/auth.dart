import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

String randomSecret([int bytes = 32]) {
  final random = Random.secure();
  return base64Url
      .encode(List<int>.generate(bytes, (_) => random.nextInt(256)))
      .replaceAll('=', '');
}

/// Restricts a directory before any identity, token hashes or pairing file exists.
/// Fails closed when the operating system cannot enforce owner-only access.
Future<void> makePrivate(Directory directory) async {
  await directory.create(recursive: true);
  if (await FileSystemEntity.type(directory.path, followLinks: false) !=
      FileSystemEntityType.directory) {
    throw const FileSystemException('Private directory must not be a link.');
  }
  if (Platform.isWindows) {
    final result = await Process.run(
      'powershell.exe',
      [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        r'$ErrorActionPreference="Stop"; $p=$env:AUDIOSUBS_PRIVATE_DIRECTORY; '
            r'$sid=[System.Security.Principal.WindowsIdentity]::GetCurrent().User; '
            r'$section=[System.Security.AccessControl.AccessControlSections]::Access; '
            r'$acl=[System.IO.Directory]::GetAccessControl($p,$section); '
            r'$acl.SetAccessRuleProtection($true,$false); '
            r'foreach($old in $acl.GetAccessRules($true,$false,[System.Security.Principal.SecurityIdentifier])) { '
            r'[void]$acl.RemoveAccessRuleSpecific($old) }; '
            r'$rule=[System.Security.AccessControl.FileSystemAccessRule]::new('
            r'$sid,"FullControl","ContainerInherit,ObjectInherit","None","Allow"); '
            r'[void]$acl.AddAccessRule($rule); [System.IO.Directory]::SetAccessControl($p,$acl); '
            r'$check=[System.IO.Directory]::GetAccessControl($p,$section); '
            r'if (!$check.AreAccessRulesProtected) { throw "Unprotected private directory" }; '
            r'$rules=$check.GetAccessRules($true,$true,[System.Security.Principal.SecurityIdentifier]); '
            r'if ($rules.Count -ne 1 -or $rules[0].IdentityReference -ne $sid -or '
            r'$rules[0].AccessControlType -ne "Allow" -or '
            r'$rules[0].FileSystemRights -ne "FullControl") { throw "Invalid private ACL" }',
      ],
      environment: {'AUDIOSUBS_PRIVATE_DIRECTORY': directory.absolute.path},
    );
    if (result.exitCode != 0) {
      throw const FileSystemException(
        'Cannot secure private server directory.',
      );
    }
  } else {
    final result = await Process.run('chmod', ['700', directory.path]);
    if (result.exitCode != 0) {
      throw const FileSystemException(
        'Cannot secure private server directory.',
      );
    }
  }
}

Future<void> privateAtomicWrite(File destination, String value) async {
  if (await FileSystemEntity.type(destination.path, followLinks: false) ==
      FileSystemEntityType.link) {
    throw const FileSystemException('Private file must not be a link.');
  }
  final temporary = File('${destination.path}.${randomSecret(12)}.tmp');
  try {
    await temporary.create();
    if (!Platform.isWindows) {
      final result = await Process.run('chmod', ['600', temporary.path]);
      if (result.exitCode != 0) {
        throw const FileSystemException('Cannot secure private server file.');
      }
    }
    await temporary.writeAsString(value, flush: true);
    await temporary.rename(destination.path);
  } finally {
    if (await temporary.exists()) await temporary.delete();
  }
}

class PairingCode {
  final String code;
  final DateTime expiresAt;
  const PairingCode(this.code, this.expiresAt);
}

class ServerAuth {
  static final Set<String> _owners = {};
  final String _ownerKey;
  final Directory privateDirectory;
  final String serverId;
  final File _state;
  final RandomAccessFile _lock;
  final Map<String, String> _clients;
  final DateTime Function() _now;
  Future<void> _saving = Future<void>.value();
  PairingCode? _pairing;
  int _attempts = 0;
  bool _closed = false;

  ServerAuth._(
    this.privateDirectory,
    this.serverId,
    this._state,
    this._lock,
    this._clients,
    this._now,
    this._ownerKey,
  );

  static Future<ServerAuth> open(
    Directory configurationDirectory, {
    DateTime Function()? now,
  }) async {
    final directory = Directory(p.join(configurationDirectory.path, 'private'));
    await directory.create(recursive: true);
    final canonical = await directory.resolveSymbolicLinks();
    final ownerKey = Platform.isWindows ? canonical.toLowerCase() : canonical;
    if (!_owners.add(ownerKey)) {
      throw StateError('This configuration already has an active owner.');
    }
    RandomAccessFile? lock;
    try {
      // Reject a second in-process owner before touching an active owner's ACL.
      await makePrivate(directory);
      final lockFile = File(p.join(directory.path, 'owner.lock'));
      if (await FileSystemEntity.type(lockFile.path, followLinks: false) ==
          FileSystemEntityType.link) {
        throw const FileSystemException('Invalid server lock.');
      }
      lock = await lockFile.open(mode: FileMode.append);
      await lock.lock(FileLock.exclusive);
      final state = File(p.join(directory.path, 'identity.json'));
      String id;
      final clients = <String, String>{};
      if (await state.exists()) {
        if (await FileSystemEntity.type(state.path, followLinks: false) !=
                FileSystemEntityType.file ||
            await state.length() > 65536) {
          throw const FormatException('Invalid private server identity.');
        }
        final json =
            jsonDecode(await state.readAsString()) as Map<String, dynamic>;
        id = json['serverId'] as String;
        if (!RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(id)) {
          throw const FormatException('Invalid private server identity.');
        }
        final stored = json['clients'] as Map<String, dynamic>;
        if (stored.length > 64) {
          throw const FormatException('Too many clients.');
        }
        for (final entry in stored.entries) {
          if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(entry.key) ||
              entry.value is! String ||
              (entry.value as String).length > 80) {
            throw const FormatException('Invalid private client record.');
          }
          clients[entry.key] = entry.value as String;
        }
      } else {
        id = randomSecret();
      }
      final auth = ServerAuth._(
        directory,
        id,
        state,
        lock,
        clients,
        now ?? DateTime.now,
        ownerKey,
      );
      await auth._save();
      return auth;
    } catch (_) {
      _owners.remove(ownerKey);
      await lock?.close();
      rethrow;
    }
  }

  int get clientCount => _clients.length;
  PairingCode? get activePairingCode {
    final pairing = _pairing;
    return !_closed &&
            pairing != null &&
            _attempts < 5 &&
            _now().isBefore(pairing.expiresAt)
        ? pairing
        : null;
  }

  PairingCode generatePairingCode() {
    if (_closed) throw StateError('Server owner controls are closed.');
    if (_clients.length >= 64) {
      throw StateError('Revoke clients before pairing more devices.');
    }
    _attempts = 0;
    return _pairing = PairingCode(
      Random.secure().nextInt(1000000).toString().padLeft(6, '0'),
      _now().add(const Duration(minutes: 2)),
    );
  }

  Future<String?> pair(String code, String deviceName) async {
    final name = deviceName.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), '').trim();
    if (!RegExp(r'^[0-9]{6}$').hasMatch(code) ||
        name.isEmpty ||
        name.length > 80) {
      return null;
    }
    final pairing = _pairing;
    if (_closed ||
        pairing == null ||
        !_now().isBefore(pairing.expiresAt) ||
        _attempts >= 5 ||
        _clients.length >= 64) {
      return null;
    }
    _attempts++;
    if (!_equal(code, pairing.code)) {
      if (_attempts >= 5) _pairing = null;
      return null;
    }
    _pairing = null; // Consume before awaiting persistent storage.
    final token = randomSecret();
    final hash = sha256.convert(utf8.encode(token)).toString();
    _clients[hash] = name;
    try {
      await _save();
    } catch (_) {
      _clients.remove(hash);
      rethrow;
    }
    return token;
  }

  bool accepts(String? authorization) {
    if (_closed ||
        authorization == null ||
        !RegExp(r'^Bearer [A-Za-z0-9_-]{43}$').hasMatch(authorization)) {
      return false;
    }
    final hash = sha256
        .convert(utf8.encode(authorization.substring(7)))
        .toString();
    return _clients.keys.any((stored) => _equal(stored, hash));
  }

  Future<void> revokeAll() async {
    _clients.clear();
    _pairing = null;
    await _save();
  }

  /// Only a new direct child of the owner-only private directory is accepted.
  Future<File> writePairingFile(String filename, PairingCode pairing) async {
    if (!RegExp(r'^[A-Za-z0-9_-]+\.json$').hasMatch(filename)) {
      throw const FormatException(
        'Pairing filename must be a simple .json name.',
      );
    }
    final file = File(p.join(privateDirectory.path, filename));
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
        FileSystemEntityType.notFound) {
      throw const FileSystemException('Pairing file already exists.');
    }
    await privateAtomicWrite(
      file,
      jsonEncode({
        'code': pairing.code,
        'expiresAt': pairing.expiresAt.toUtc().toIso8601String(),
        'serverId': serverId,
      }),
    );
    return file;
  }

  Future<void> _save() {
    final content = jsonEncode({'serverId': serverId, 'clients': _clients});
    final operation = _saving.then((_) => privateAtomicWrite(_state, content));
    _saving = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return operation;
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _pairing = null;
    await _saving;
    try {
      await _lock.unlock();
    } finally {
      await _lock.close();
      _owners.remove(_ownerKey);
    }
  }
}

bool _equal(String a, String b) {
  var difference = a.length ^ b.length;
  for (var i = 0; i < a.length && i < b.length; i++) {
    difference |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
  }
  return difference == 0;
}
