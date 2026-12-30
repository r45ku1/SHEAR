// Round 13 WH-R13-1: the session lock and the directory fsync run on every
// platform but Windows (Android, macOS, iOS, Linux arm64 too). They opened
// "libc.so.6" (Linux glibc only) with Linux x86-64 open(2) flags, so on
// Android, macOS and iOS persist() threw before anything was written and a
// new wallet was never saved. They now use the platform loader and flags the
// ACL module already uses, and declare open(2) as the variadic function it is
// (Apple arm64 passes the variadic mode on the stack).
import 'dart:ffi';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_shewall_acl.dart';

void main() {
  test('open(2) flags are the platform values', () {
    final x64 = posixOpenFlags(apple: false, abi: Abi.linuxX64);
    expect((x64.rdwr, x64.creat, x64.directory), (2, 0x40, 0x10000));
    final arm = posixOpenFlags(apple: false, abi: Abi.linuxArm64);
    expect((arm.rdwr, arm.creat, arm.directory), (2, 0x40, 0x4000), reason: 'arm64 O_DIRECTORY is 040000');
    final android = posixOpenFlags(apple: false, abi: Abi.androidArm64);
    expect(android.directory, 0x4000);
    final apple = posixOpenFlags(apple: true, abi: Abi.macosArm64);
    expect((apple.rdwr, apple.creat, apple.directory), (2, 0x200, 0x100000));
  });

  test('the session lock and directory fsync use the platform libc and flags, and a variadic open', () {
    final src = File('lib/shear_session.dart').readAsStringSync();
    expect(src.contains("'libc.so.6'"), isFalse, reason: 'no glibc-only library name');
    expect(RegExp(r'openFd\(native, 66,').hasMatch(src), isFalse, reason: 'no raw x86-64 O_RDWR|O_CREAT');
    expect(RegExp(r'openDir\(native, 65536,').hasMatch(src), isFalse, reason: 'no raw x86-64 O_DIRECTORY');
    expect(RegExp(r'openPosixLibc\(\)').allMatches(src).length, greaterThanOrEqualTo(3),
        reason: 'lock, unlock and directory fsync all load the platform libc');
    expect(RegExp(r'posixOpenFlagsHere\(\)').allMatches(src).length, greaterThanOrEqualTo(2),
        reason: 'the lock and the directory open use the platform flags');
    expect(RegExp(r"VarArgs<\(Int32,\)>\), int Function\(Pointer<Utf8>, int, int\)>\('open'\)").allMatches(src).length, greaterThanOrEqualTo(2),
        reason: 'open(2) is declared variadic at both call sites');
  });

  test('the platform libc loads and binds flock, open and fsync here', () {
    final libc = openPosixLibc();
    expect(libc.providesSymbol('flock'), isTrue);
    expect(libc.providesSymbol('open'), isTrue);
    expect(libc.providesSymbol('fsync'), isTrue);
  });

  test('round 15 CA P3-6: the Apple flag choice is made in one place that names macOS and iOS', () {
    final acl = File('lib/shear_shewall_acl.dart').readAsStringSync();
    expect(
      RegExp(r'posixOpenFlagsHere\(\) =>\s*posixOpenFlags\(apple: Platform\.isMacOS \|\| Platform\.isIOS, abi: Abi\.current\(\)\);')
          .hasMatch(acl),
      isTrue,
      reason: 'macOS and iOS both take the Apple flags',
    );
    final session = File('lib/shear_session.dart').readAsStringSync();
    expect(session.contains('posixOpenFlags(apple:'), isFalse, reason: 'no call site picks the platform itself');
    expect(RegExp(r'posixOpenFlagsHere\(\)').allMatches(session).length, 5,
        reason: 'the directory open, the session lock, its never-waiting form, the Privacy VPN plan lock and the private part file all use it');
    expect(posixOpenFlagsHere().rdwr, 2);
  });
}
