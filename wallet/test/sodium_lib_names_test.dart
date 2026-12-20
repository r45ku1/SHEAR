import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_sodium.dart';

void main() {
  test('Windows opens the libsodium.dll the pack puts beside shear_wallet.exe, by full path only', () {
    final names = ShearSodium.libNamesFor(operatingSystem: 'windows', exeDir: r'C:\Apps\Shear Wallet');
    expect(names, [r'C:\Apps\Shear Wallet\libsodium.dll']);
  });

  test('Windows with no executable folder opens nothing by search path', () {
    // A bare name would load whatever libsodium.dll the DLL search order
    // finds first (the current folder, PATH).
    expect(ShearSodium.libNamesFor(operatingSystem: 'windows', exeDir: null), isEmpty);
  });

  test('Android, Linux and macOS keep their names', () {
    expect(ShearSodium.libNamesFor(operatingSystem: 'android', exeDir: '/data/app/x'), ['libsodium.so']);
    final linux = ShearSodium.libNamesFor(operatingSystem: 'linux', exeDir: '/opt/shear');
    expect(linux.first, '/opt/shear/lib/libsodium.so.26');
    expect(linux, contains('libsodium.so.23'));
    final mac = ShearSodium.libNamesFor(operatingSystem: 'macos', exeDir: '/Applications/Shear.app/Contents/MacOS');
    expect(mac.first, '/Applications/Shear.app/Contents/MacOS/../Frameworks/libsodium.26.dylib');
    expect(mac, contains('/opt/homebrew/lib/libsodium.dylib'));
  });
}
