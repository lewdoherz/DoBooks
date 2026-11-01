import 'dart:io';

import 'main.dart' as reader;
import 'server_screen.dart';

Future<void> main(List<String> arguments) async {
  if (!Platform.isWindows) {
    throw UnsupportedError('Use lib/main.dart for Android player builds.');
  }
  await reader.launchReader(
    arguments,
    serverScreenBuilder: (directory) =>
        DesktopServerScreen(configurationDirectory: directory),
  );
}
