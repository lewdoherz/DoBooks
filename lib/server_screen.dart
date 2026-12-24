import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import 'branding.dart';
import 'server/library_server.dart';

/// App-process-scoped Windows host. Screen navigation never stops clients.
/// The parent may call [stop] during an explicit app shutdown if desired.
class DesktopServerHost extends ChangeNotifier {
  static final DesktopServerHost instance = DesktopServerHost._();
  DesktopServerHost._();
  LibraryServer? _server;
  LibraryServerOptions? _options;
  Future<void>? _operation;
  LibraryServer? get server => _server;
  LibraryServerOptions? get options => _options;
  bool get isBusy => _operation != null;

  Future<void> start(LibraryServerOptions options) async {
    if (isBusy || _server != null) {
      throw StateError('Server is already starting or running.');
    }
    _options = options;
    final operation = LibraryServer.start(options).then<void>((server) {
      _server = server;
    });
    _operation = operation;
    notifyListeners();
    try {
      await operation;
    } finally {
      _operation = null;
      notifyListeners();
    }
  }

  Future<void> stop() async {
    final pending = _operation;
    if (pending != null) {
      await pending;
      return stop();
    }
    final server = _server;
    if (server == null) return;
    final operation = server.stop();
    _operation = operation;
    notifyListeners();
    try {
      await operation;
    } finally {
      _server = null;
      _operation = null;
      notifyListeners();
    }
  }
}

/// Windows-only entry point, presented explicitly by the library owner.
class DesktopServerScreen extends StatefulWidget {
  final Directory configurationDirectory;
  const DesktopServerScreen({super.key, required this.configurationDirectory});
  @override
  State<DesktopServerScreen> createState() => _DesktopServerScreenState();
}

class _DesktopServerScreenState extends State<DesktopServerScreen> {
  final _source = TextEditingController();
  final _bind = TextEditingController(text: '127.0.0.1');
  final _port = TextEditingController(text: '8765');
  final _name = TextEditingController(text: defaultLibraryName);
  final _certificate = TextEditingController();
  final _key = TextEditingController();
  final _host = DesktopServerHost.instance;
  bool _lanHttp = false, _tls = false, _acting = false;
  bool get _busy => _acting || _host.isBusy;
  LibraryServer? get _server => _host.server;
  PairingCode? _pairing;
  Timer? _expiry;
  String? _error;

  @override
  void initState() {
    super.initState();
    final options = _host.options;
    if (options != null) {
      _source.text = options.libraryDirectory.path;
      _bind.text = options.bindAddress;
      _port.text = '${options.port}';
      _name.text = options.name;
      _lanHttp = options.allowLanHttp;
      _tls = options.certificatePath != null;
      _certificate.text = options.certificatePath ?? '';
      _key.text = options.privateKeyPath ?? '';
    }
    _pairing = _server?.activePairingCode;
    _host.addListener(_hostChanged);
    _expiry = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && _server != null) {
        setState(() => _pairing = _server?.activePairingCode);
      }
    });
  }

  void _hostChanged() {
    if (mounted) setState(() => _pairing = _server?.activePairingCode);
  }

  Future<void> _action(Future<void> Function() action) async {
    setState(() {
      _acting = true;
      _error = null;
    });
    try {
      await action();
    } catch (_) {
      if (mounted) {
        setState(
          () => _error =
              'The server action failed. Check the source/config directory permissions, '
              'IP address, port, and TLS certificate/key. No network settings were changed.',
        );
      }
    } finally {
      if (mounted) setState(() => _acting = false);
    }
  }

  Future<void> _start() => _action(() async {
    if (!Platform.isWindows) {
      throw UnsupportedError('Windows server controls only.');
    }
    final port = int.tryParse(_port.text.trim());
    if (port == null || _source.text.trim().isEmpty) {
      setState(
        () => _error = 'Choose a source folder and enter a valid TCP port.',
      );
      return;
    }
    await _host.start(
      LibraryServerOptions(
        libraryDirectory: Directory(_source.text.trim()),
        configurationDirectory: widget.configurationDirectory,
        bindAddress: _bind.text.trim(),
        port: port,
        name: _name.text.trim(),
        allowLanHttp: _lanHttp,
        certificatePath: _tls ? _certificate.text.trim() : null,
        privateKeyPath: _tls ? _key.text.trim() : null,
      ),
    );
  });

  Future<void> _stop() => _action(() async {
    setState(() => _pairing = null);
    await _host.stop();
  });

  Future<void> _pair() => _action(() async {
    final pairing = _server!.generatePairingCode();
    setState(() => _pairing = pairing);
  });

  Future<void> _revoke() => _action(() async {
    await _server!.revokeAllClients();
    if (mounted) setState(() => _pairing = null);
  });

  Future<void> _pickSource() => _action(() async {
    final directory = await FilePicker.getDirectoryPath(
      dialogTitle: 'Choose read-only .abook source folder',
    );
    if (directory != null && mounted) setState(() => _source.text = directory);
  });

  Future<void> _pickTls(TextEditingController controller, String title) =>
      _action(() async {
        final selected = await FilePicker.pickFile(
          dialogTitle: title,
          type: FileType.any,
        );
        if (selected?.path != null && mounted) {
          setState(() => controller.text = selected!.path!);
        }
      });

  @override
  void dispose() {
    _expiry?.cancel();
    _host.removeListener(_hostChanged);
    for (final controller in [
      _source,
      _bind,
      _port,
      _name,
      _certificate,
      _key,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final server = _server;
    final editable = server == null && !_busy;
    return Scaffold(
      appBar: AppBar(title: const Text('Personal LAN library server')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 800),
          child: ListView(
            padding: const EdgeInsets.all(24),
            children: [
              const Text(
                'Share your own .abook library with your devices. The source folder '
                'is read-only; only its top-level .abook files are published. '
                'This server starts only when you press Start and keeps running while you read or browse. '
                'Use Stop server to disconnect clients; exiting the app also stops it. '
                'No firewall or router settings are changed.',
              ),
              const SizedBox(height: 20),
              TextField(
                controller: _source,
                enabled: editable,
                decoration: InputDecoration(
                  labelText: 'Source folder',
                  suffixIcon: IconButton(
                    onPressed: editable ? _pickSource : null,
                    tooltip: 'Choose source folder',
                    icon: const Icon(Icons.folder_open),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _name,
                enabled: editable,
                maxLength: 80,
                decoration: const InputDecoration(
                  labelText: 'Public server name',
                ),
              ),
              TextField(
                controller: _bind,
                enabled: editable,
                decoration: const InputDecoration(
                  labelText: 'Bind IP address',
                  helperText: '127.0.0.1 is private to this PC. Enter your LAN IP or 0.0.0.0 explicitly to share.',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _port,
                enabled: editable,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'TCP port (0–65535)',
                ),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: _tls,
                onChanged: editable
                    ? (value) => setState(() => _tls = value)
                    : null,
                title: const Text('Use TLS (HTTPS)'),
                subtitle: const Text(
                  'Provide a PEM certificate chain and key. Clients must normally trust the certificate.',
                ),
              ),
              if (_tls) ...[
                TextField(
                  controller: _certificate,
                  enabled: editable,
                  decoration: InputDecoration(
                    labelText: 'Certificate chain PEM file',
                    suffixIcon: IconButton(
                      onPressed: editable
                          ? () => _pickTls(
                              _certificate,
                              'Choose TLS certificate chain',
                            )
                          : null,
                      icon: const Icon(Icons.file_open),
                      tooltip: 'Choose certificate',
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _key,
                  enabled: editable,
                  decoration: InputDecoration(
                    labelText: 'Private key PEM file',
                    suffixIcon: IconButton(
                      onPressed: editable
                          ? () => _pickTls(_key, 'Choose TLS private key')
                          : null,
                      icon: const Icon(Icons.file_open),
                      tooltip: 'Choose private key',
                    ),
                  ),
                ),
              ] else
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: _lanHttp,
                  onChanged: editable
                      ? (value) => setState(() => _lanHttp = value ?? false)
                      : null,
                  title: const Text(
                    'I trust this private LAN and consent to unencrypted HTTP',
                  ),
                  subtitle: const Text(
                    'HTTP exposes library traffic and bearer credentials to network observers. '
                    'Do not use public Wi-Fi or expose this port to the Internet.',
                  ),
                ),
              const SizedBox(height: 20),
              Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  FilledButton.icon(
                    onPressed: editable ? _start : null,
                    icon: const Icon(Icons.play_arrow),
                    label: const Text('Start server'),
                  ),
                  OutlinedButton.icon(
                    onPressed: server != null && !_busy ? _stop : null,
                    icon: const Icon(Icons.stop),
                    label: const Text('Stop server'),
                  ),
                ],
              ),
              if (_busy)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 16),
                  child: LinearProgressIndicator(),
                ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 16),
                  child: Text(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              if (server != null) ...[
                const Divider(height: 32),
                Text(
                  'Running: ${server.usesTls ? 'https' : 'http'}://'
                  '${server.boundAddress.contains(':') ? '[${server.boundAddress}]' : server.boundAddress}:${server.port}',
                ),
                if (server.boundAddress == '0.0.0.0' ||
                    server.boundAddress == '::')
                  const Text(
                    'On the other device enter this PC’s actual LAN IP, not the wildcard bind address.',
                  ),
                Text(
                  'Paired clients: ${server.clientCount}. Identity and credentials persist privately across restarts.',
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: [
                    FilledButton.tonal(
                      onPressed: _busy ? null : _pair,
                      child: const Text('Generate private pairing code'),
                    ),
                    OutlinedButton(
                      onPressed: _busy ? null : _revoke,
                      child: const Text('Revoke all clients'),
                    ),
                    OutlinedButton(
                      onPressed: _busy ? null : () => _action(server.refresh),
                      child: const Text('Refresh catalog'),
                    ),
                  ],
                ),
                if (_pairing != null)
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Private owner pairing code — share only with your intended device',
                          ),
                          SelectableText(
                            _pairing!.code,
                            style: Theme.of(context).textTheme.headlineLarge,
                          ),
                          const Text(
                            'One use, expires after two minutes, disabled after five incorrect attempts. '
                            'Generating another code replaces this one.',
                          ),
                        ],
                      ),
                    ),
                  ),
                if (server.warnings.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  const Text('Catalog warnings'),
                  ...server.warnings.map((warning) => Text('• $warning')),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }
}
