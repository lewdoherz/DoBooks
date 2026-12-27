import 'dart:io';

import 'package:path/path.dart' as p;

Future<(String, List<String>)> preparationInvocation() async {
  final executable = File(Platform.resolvedExecutable).parent;
  final packaged = File(
    p.join(executable.path, 'preparation_runtime', 'prepare.exe'),
  );
  if (await packaged.exists()) return (packaged.path, <String>[]);
  final visited = <String>{};
  for (final start in [Directory.current, executable]) {
    var root = start;
    for (var depth = 0; depth < 10; depth++) {
      if (visited.add(root.path)) {
        final bundled = File(
          p.join(root.path, 'worker', 'runtime', 'prepare', 'prepare.exe'),
        );
        if (await bundled.exists()) return (bundled.path, <String>[]);
        final python = File(
          p.join(root.path, 'worker', '.venv', 'Scripts', 'python.exe'),
        );
        final script = File(p.join(root.path, 'worker', 'prepare.py'));
        if (await python.exists() && await script.exists()) {
          return (python.path, ['-u', script.path]);
        }
      }
      final parent = root.parent;
      if (parent.path == root.path) break;
      root = parent;
    }
  }
  throw StateError(
    'Preparation runtime is not installed. Run scripts/setup_worker.ps1 from the project folder.',
  );
}
