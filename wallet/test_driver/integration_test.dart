// The standard integration_test driver for `flutter drive`, with a
// screenshot hook: binding.takeScreenshot(name) on the device lands as
// <C1120_SHOT_DIR or build/integration_shots>/<name>.png on the host.
import 'dart:io';

import 'package:integration_test/integration_test_driver_extended.dart';

Future<void> main() => integrationDriver(
      onScreenshot: (String name, List<int> bytes, [Map<String, Object?>? args]) async {
        final dir = Platform.environment['C1120_SHOT_DIR'] ?? 'build/integration_shots';
        final file = File('$dir/$name.png');
        file.parent.createSync(recursive: true);
        file.writeAsBytesSync(bytes);
        return true;
      },
    );
