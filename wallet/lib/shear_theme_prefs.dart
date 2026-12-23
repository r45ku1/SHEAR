// The wallet's dark/light choice, kept beside session.json in a small clear-text file (Owner
// card, 21 Dec 2026). session.json is sealed: a locked wallet cannot read or write it, so a theme
// kept only there could not be applied before the first frame or saved from the lock screen. This
// file holds the theme and nothing else: {"dark": true} or {"dark": false}. Anything else in it
// reads as no choice. Checked by test/theme_prefs_test.dart.
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

const kShearThemePrefsName = 'theme.json';

class ShearThemePrefs {
  ShearThemePrefs(this.file);

  /// The prefs file in the folder of the session file `store`.
  factory ShearThemePrefs.beside(File store) => ShearThemePrefs(File(p.join(store.parent.path, kShearThemePrefsName)));

  final File file;

  /// The saved choice: true dark, false light, null when none is saved or the file is not one.
  /// Synchronous and small, so the app reads it before its first frame.
  bool? readDark() {
    try {
      if (!file.existsSync()) return null;
      final j = jsonDecode(file.readAsStringSync());
      if (j is! Map || j.length != 1) return null;
      final dark = j['dark'];
      return dark is bool ? dark : null;
    } catch (_) {
      return null;
    }
  }

  // The writes asked for, one after another: two quick toggles never write at once, and the
  // last one asked for is the one the file keeps.
  Future<void> _last = Future<void>.value();
  int _seq = 0;

  /// Saves the choice: a whole new file put in place in one step, so a crash leaves the old one.
  /// Each write has a temporary file of its own and waits for the one before it.
  Future<void> writeDark(bool dark) {
    final n = _seq++;
    final next = _last.catchError((Object _) {}).then((_) async {
      await file.parent.create(recursive: true);
      final tmp = File('${file.path}.${identityHashCode(this)}.$n.tmp');
      await tmp.writeAsString(jsonEncode({'dark': dark}), flush: true);
      await tmp.rename(file.path);
    });
    _last = next;
    return next;
  }
}
