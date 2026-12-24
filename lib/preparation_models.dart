import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Downloads stay in per-user storage. A personal portable build can also
/// carry local models alongside the application, even on a read-only drive.
class PreparationModels {
  const PreparationModels(this.downloads, this.portable);

  final String downloads;
  final String portable;

  static const english = 'small.en';

  String speech(String name) {
    for (final root in [downloads, portable]) {
      final directory = p.join(root, name);
      if (File(p.join(directory, 'model.bin')).existsSync() &&
          File(p.join(directory, 'config.json')).existsSync()) {
        return directory;
      }
    }
    return p.join(downloads, name);
  }

  String? timingFor(String speechDirectory) {
    for (final root in {p.dirname(speechDirectory), downloads, portable}) {
      final file = File(p.join(root, 'wav2vec2-base-960h', 'model.onnx'));
      if (file.existsSync()) return file.path;
    }
    return null;
  }
}

bool supportsCudaDefaults(String output) {
  final fields = output.trim().split('\n').first.split(',');
  if (fields.length != 2) return false;
  final capability = double.tryParse(fields.first.trim()) ?? 0;
  final driver = int.tryParse(fields.last.trim().split('.').first) ?? 0;
  return capability >= 7 && driver >= 528;
}

Future<bool> hasLocalCuda(String executableDirectory) async {
  if (!Platform.isWindows) return false;
  final system = Platform.environment['SystemRoot'];
  if (system == null) return false;
  final query = File(p.join(system, 'System32', 'nvidia-smi.exe'));
  final runtime = p.join(
    executableDirectory,
    'preparation_runtime',
    '_internal',
    'nvidia',
  );
  if (!query.existsSync() ||
      !File(p.join(runtime, 'cublas', 'bin', 'cublas64_12.dll')).existsSync() ||
      !File(p.join(runtime, 'cudnn', 'bin', 'cudnn64_9.dll')).existsSync()) {
    return false;
  }
  try {
    final result = await Process.run(query.path, [
      '--query-gpu=compute_cap,driver_version',
      '--format=csv,noheader,nounits',
    ]).timeout(const Duration(seconds: 4));
    return result.exitCode == 0 &&
        supportsCudaDefaults(result.stdout as String);
  } on ProcessException {
    return false;
  } on TimeoutException {
    return false;
  }
}
