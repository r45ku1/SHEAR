// C-705 (frame time, 7 Dec 2026): the Linux money-flow leg ran only under
// xvfb-run, a software X server, so its raster figures timed software
// rendering (the pool has no GPU) and not the wallet. The owner allowed a
// Linux install on the laptop, whose WSLg display draws through the GPU. The
// runner takes --display current to run on the session's own display, keeps
// Xvfb as the default, refuses `current` with no display, and names the
// display it used in its report, so a figure is never read as the other kind.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

Future<ProcessResult> _run(List<String> args, Map<String, String> env) => Process.run(
      'bash',
      ['integration_test/run_money_flow_linux.sh', ...args],
      environment: env,
      includeParentEnvironment: false,
    );

void main() {
  final runner = File('integration_test/run_money_flow_linux.sh').readAsStringSync();
  final code = runner.split('\n').where((l) => !l.trimLeft().startsWith('#')).join('\n');

  test('xvfb is the default and the only launch through xvfb-run', () {
    expect(RegExp(r'''DISPLAY_MODE=xvfb''').hasMatch(code), isTrue, reason: 'default display');
    for (final line in code.split('\n').where((l) => l.contains('flutter drive') || l.contains('flutter test --no-pub'))) {
      expect(line.contains(r'"${LAUNCH[@]}"'), isTrue, reason: 'each flutter launch goes through the display choice: $line');
    }
    expect(code.contains(r'LAUNCH=(xvfb-run -a -s "-screen 0 1280x800x24")'), isTrue);
  });

  test('--display current with no display is refused before anything runs', () async {
    if (!Platform.isLinux) return;
    final path = Platform.environment['PATH'] ?? '/usr/bin:/bin';
    final r = await _run(['--display', 'current'], {'PATH': path, 'HOME': Directory.systemTemp.path});
    expect(r.exitCode, 2);
    expect('${r.stderr}', contains('--display current needs DISPLAY or WAYLAND_DISPLAY'));
  });

  test('an unknown --display value is refused', () async {
    if (!Platform.isLinux) return;
    final path = Platform.environment['PATH'] ?? '/usr/bin:/bin';
    final r = await _run(['--display', 'gpu'], {'PATH': path, 'HOME': Directory.systemTemp.path});
    expect(r.exitCode, 2);
    expect('${r.stderr}', contains('--display must be xvfb or current'));
  });

  test('the report names the display used', () {
    expect(code.contains(r'echo "MONEY_FLOW_LINUX display $DISPLAY_MODE'), isTrue);
  });
}
