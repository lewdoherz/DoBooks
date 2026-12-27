import 'package:audiosubs_reader/appearance.dart';
import 'package:audiosubs_reader/appearance_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _PreviewPreferences extends ChangeNotifier
    implements AppearanceController {
  @override
  ReaderPreferences value = const ReaderPreferences();
  @override
  Future<void> update(ReaderPreferences next) async {
    value = next;
    notifyListeners();
  }

  @override
  Future<void> flush() async {}
}

void main() {
  for (final size in [const Size(320, 610), const Size(1280, 800)]) {
    testWidgets('save and recall a theme at $size', (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = size;
      addTearDown(t.view.reset);
      final controller = _PreviewPreferences();
      await t.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showAppearancePanel(context, controller),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      Future<void> tap(String label) async {
        final item = find.text(label).last;
        await t.ensureVisible(item);
        await t.pumpAndSettle();
        await t.tap(item);
        await t.pumpAndSettle();
      }

      await tap('Open');
      await tap('Themes');
      await tap('Dusk');
      await tap('Save current theme');
      await t.enterText(find.byType(TextFormField).last, 'Travelling');
      await tap('Save');
      expect(controller.value.savedStyles.keys, ['Travelling']);
      await tap('Paper');
      expect(controller.value.themeMode, ThemeMode.light);
      await tap('Travelling');
      expect(controller.value.themeMode, ThemeMode.dark);
      await tap('Custom page & accent');
      await t.enterText(find.byType(TextFormField).first, '#192334');
      await tap('Apply');
      expect(controller.value.paperArgb, 0xff192334);
      await t.ensureVisible(find.byTooltip('Manage Travelling'));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('Manage Travelling'));
      await t.pumpAndSettle();
      await tap('Delete theme');
      expect(controller.value.savedStyles, isEmpty);
      await tap('Undo');
      expect(controller.value.savedStyles.keys, ['Travelling']);
      await t.tap(find.byTooltip('Close appearance'));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
    });
  }
}
