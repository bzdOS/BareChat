// Every native file dialog the app opens is owned by the app's window. An
// unowned one (file_picker's default on Windows) can drop behind the app; its
// isolate stays blocked in the dialog call and the closed app's process lives
// on. The branch is chosen by Platform, so the calls are read from the source.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('every FilePicker.platform dialog locks its parent window', () {
    final call = RegExp(
      r'FilePicker\.platform\s*\.\s*(pickFiles|saveFile|getDirectoryPath)\(([^;]*?)\);',
    );
    var calls = 0;
    final unowned = <String>[];
    for (final file in Directory('lib').listSync(recursive: true)) {
      if (file is! File || !file.path.endsWith('.dart')) continue;
      final code = file
          .readAsLinesSync()
          .where((line) => !line.trimLeft().startsWith('//'))
          .join('\n');
      for (final m in call.allMatches(code)) {
        calls++;
        if (!m[2]!.contains('lockParentWindow: true')) {
          unowned.add('${file.path}: ${m[1]}');
        }
      }
    }
    expect(calls, greaterThan(0));
    expect(unowned, isEmpty);
  });
}
