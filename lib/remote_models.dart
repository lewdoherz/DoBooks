import 'book.dart';

/// Safe, user-facing failures. Never includes upstream URLs or credentials.
class RemoteLibraryException implements Exception {
  final String code, message;
  const RemoteLibraryException(this.code, this.message);
  @override
  String toString() => message;
}

String remoteText(dynamic value, String label, {int limit = 1000}) {
  if (value is! String ||
      value.isEmpty ||
      value.length > limit ||
      RegExp(r'[\x00-\x1f\x7f]').hasMatch(value)) {
    throw RemoteLibraryException('protocol', 'Invalid $label.');
  }
  return value;
}

String remoteBookId(dynamic value) {
  final id = remoteText(value, 'book ID', limit: 100);
  if (!RegExp(r'^[a-zA-Z0-9_-]{1,100}$').hasMatch(id)) {
    throw const RemoteLibraryException('protocol', 'Invalid book ID.');
  }
  try {
    return safeBookPath(id);
  } on FormatException {
    throw const RemoteLibraryException('protocol', 'Invalid book ID.');
  }
}

Uri remoteOrigin(String value, {required bool allowHttp}) {
  final uri = Uri.tryParse(value);
  if (uri == null ||
      !uri.hasAuthority ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment ||
      (uri.path.isNotEmpty && uri.path != '/') ||
      !{'https', 'http'}.contains(uri.scheme) ||
      uri.port < 1 ||
      uri.port > 65535 ||
      value.contains('\\') ||
      RegExp(r'[\s\x00-\x1f\x7f]').hasMatch(value)) {
    throw const RemoteLibraryException(
      'address',
      'Enter a bare HTTP or HTTPS server address without a path or credentials.',
    );
  }
  if (uri.scheme == 'http' && !allowHttp) {
    throw const RemoteLibraryException(
      'consent',
      'HTTP requires explicit trusted-LAN consent.',
    );
  }
  return uri.replace(path: '');
}

/// An invite is plain text. The code is only sent in a pairing POST.
class LibraryInvite {
  final Uri origin;
  final String code;
  const LibraryInvite._(this.origin, this.code);

  factory LibraryInvite.parse(String input) {
    const invalid = RemoteLibraryException(
      'invite',
      'Paste the library address followed by its six-digit code.',
    );
    if (input.length > 1024) throw invalid;
    final parts = input.trim().split(RegExp(r'\s+'));
    if (parts.length != 2 || !RegExp(r'^[0-9]{6}$').hasMatch(parts.last)) {
      throw invalid;
    }
    final address = parts.first;
    final url = address.contains('://') ? address : 'https://$address';
    final uri = remoteOrigin(url, allowHttp: false);
    if (uri.scheme != 'https' ||
        address.contains('@') ||
        address.contains('%') ||
        !RegExp(r'^[a-zA-Z0-9.-]+$').hasMatch(uri.host) ||
        uri.host
            .split('.')
            .any((label) => label.isEmpty || label.length > 63)) {
      throw invalid;
    }
    return LibraryInvite._(uri, parts.last);
  }
}

class RemoteServerConfig {
  final String id, name, baseUrl, token, serverId;
  final bool allowHttp;
  // Local transport setting. Never accepted from a server or serialized.
  final String? connectIp;
  const RemoteServerConfig({
    required this.id,
    required this.name,
    required this.baseUrl,
    required this.token,
    required this.serverId,
    required this.allowHttp,
    this.connectIp,
  });

  factory RemoteServerConfig.fromJson(
    Map<String, dynamic> json, {
    String? connectIp,
  }) {
    final allowHttp = json['allowHttp'];
    if (allowHttp is! bool) {
      throw const RemoteLibraryException(
        'protocol',
        'Invalid server configuration.',
      );
    }
    final config = RemoteServerConfig(
      id: remoteBookId(json['id']),
      name: remoteText(json['name'], 'server name', limit: 200),
      baseUrl: remoteText(json['baseUrl'], 'server address', limit: 2048),
      token: remoteText(json['token'], 'server credentials', limit: 1024),
      serverId: remoteText(json['serverId'], 'server identity', limit: 200),
      allowHttp: allowHttp,
      connectIp: connectIp,
    );
    remoteOrigin(config.baseUrl, allowHttp: allowHttp);
    if (RegExp(r'\s').hasMatch(config.token)) {
      throw const RemoteLibraryException(
        'protocol',
        'Invalid server credentials.',
      );
    }
    return config;
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'baseUrl': baseUrl,
    'token': token,
    'serverId': serverId,
    'allowHttp': allowHttp,
  };
}

class RemoteBookEntry {
  final BookFormat format;
  final String id, title, author, revision, sha256;
  final int packageBytes, expandedBytes;
  final int indexBytes;
  final String? indexHash;
  final String? coverPath, syncManifest;
  final bool passages, textPlaces, editionLinks;
  final int? detailsVersion, planVersion;
  const RemoteBookEntry({
    this.format = BookFormat.paired,
    required this.id,
    required this.title,
    required this.author,
    required this.revision,
    required this.sha256,
    required this.packageBytes,
    required this.expandedBytes,
    this.indexBytes = 0,
    this.indexHash,
    this.coverPath,
    this.syncManifest,
    this.passages = false,
    this.textPlaces = false,
    this.editionLinks = false,
    this.detailsVersion,
    this.planVersion,
  });

  factory RemoteBookEntry.fromJson(Map<String, dynamic> json) {
    final compact = json['indexVersion'] == 1;
    final bytes = json['indexBytes'], digest = json['indexHash'];
    if (compact &&
        (bytes is! int ||
            bytes <= 0 ||
            bytes > 64 * 1024 * 1024 ||
            digest is! String ||
            !RegExp(r'^[a-f0-9]{64}$').hasMatch(digest))) {
      throw const RemoteLibraryException('protocol', 'Invalid reading index.');
    }
    final syncManifest = json['syncManifest'];
    if (syncManifest != null &&
        (syncManifest is! String ||
            !RegExp(r'^[0-9a-f]{64}$').hasMatch(syncManifest))) {
      throw const RemoteLibraryException('protocol', 'Invalid sync edition.');
    }
    final revision = json['revision'];
    final hash = json['sha256'];
    final packageBytes = json['packageBytes'];
    final expandedBytes = json['expandedBytes'];
    if (revision is! String ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(revision) ||
        hash != revision ||
        packageBytes is! int ||
        packageBytes <= 0 ||
        packageBytes > 64 * 1024 * 1024 * 1024 ||
        expandedBytes is! int ||
        expandedBytes <= 0 ||
        expandedBytes > 64 * 1024 * 1024 * 1024) {
      throw const RemoteLibraryException(
        'protocol',
        'Invalid book revision or size.',
      );
    }
    final title = remoteText(json['title'], 'book title', limit: 4096);
    if (title.trim().isEmpty) {
      throw const RemoteLibraryException('protocol', 'Invalid book title.');
    }
    final author = json['author'];
    if (author is! String ||
        author.length > 4096 ||
        RegExp(r'[\x00-\x1f\x7f]').hasMatch(author)) {
      throw const RemoteLibraryException('protocol', 'Invalid book author.');
    }
    String? cover;
    if (json['coverPath'] != null) {
      try {
        cover = safeBookPath(
          remoteText(json['coverPath'], 'cover path', limit: 4096),
        );
      } on FormatException {
        throw const RemoteLibraryException('protocol', 'Invalid cover path.');
      }
    }
    return RemoteBookEntry(
      format: BookFormat.parse(json['format']),
      id: remoteBookId(json['id']),
      title: title,
      author: author,
      revision: revision,
      sha256: revision,
      packageBytes: packageBytes,
      indexBytes: compact ? bytes : 0,
      indexHash: compact ? digest : null,
      expandedBytes: expandedBytes,
      coverPath: cover,
      syncManifest: syncManifest as String?,
      passages: syncManifest != null && json['passages'] == 1,
      editionLinks: syncManifest != null && json['editionLinks'] == 1,
      textPlaces: syncManifest != null && json['textPlaces'] == 1,
      planVersion:
          syncManifest != null &&
              json['planVersion'] is int &&
              (json['planVersion'] as int) >= 0
          ? json['planVersion'] as int
          : null,
      detailsVersion:
          syncManifest != null &&
              json['detailsVersion'] is int &&
              (json['detailsVersion'] as int) >= 0
          ? json['detailsVersion'] as int
          : null,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'author': author,
    'revision': revision,
    'sha256': sha256,
    if (format != BookFormat.paired) 'format': format.name,
    'packageBytes': packageBytes,
    if (indexHash != null) ...{
      'indexVersion': 1,
      'indexBytes': indexBytes,
      'indexHash': indexHash,
    },
    'expandedBytes': expandedBytes,
    if (coverPath != null) 'coverPath': coverPath,
    if (syncManifest != null) 'syncManifest': syncManifest,
    if (passages) 'passages': 1,
    if (textPlaces) 'textPlaces': 1,
    if (editionLinks) 'editionLinks': 1,
    if (planVersion != null) 'planVersion': planVersion,
    if (detailsVersion != null) 'detailsVersion': detailsVersion,
  };
}

class RemoteDownloadStatus {
  final String bookId;
  final int receivedBytes, totalBytes;
  final String phase;
  final bool cancelling;
  const RemoteDownloadStatus({
    required this.bookId,
    required this.receivedBytes,
    required this.totalBytes,
    required this.phase,
    this.cancelling = false,
  });
}
