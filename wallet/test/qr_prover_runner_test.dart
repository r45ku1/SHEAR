// The wallet's prover runner against stand-in programs (lanes C-1161 item 2): where the proof
// file sits, what a program that hangs or misbehaves costs the wallet, and what is left of the
// inputs afterwards. The stand-ins are shell scripts, so these run where /bin/sh is; the runner
// itself is the same code on every system. The real program is in qr_prover_test.dart.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_prover.dart';
import 'package:shear_wallet/qr/qr_suite.dart';

void main() {
  late Directory box;

  setUp(() => box = Directory.systemTemp.createTempSync('qr-runner-test'));
  tearDown(() => box.deleteSync(recursive: true));

  // A stand-in program: a shell script with this body. $3 is the proof file it is to write.
  String program(String name, String body) {
    final f = File('${box.path}/$name')..writeAsStringSync('#!/bin/sh\n$body\n');
    Process.runSync('chmod', ['+x', f.path]);
    return f.path;
  }

  Matcher fails(String reason) => throwsA(isA<QrError>().having((e) => e.reason, 'reason', reason));

  test('each proof is written in a folder of its own that no other program can name, and the folder is gone afterwards', () async {
    final seen = File('${box.path}/seen');
    final work = Directory('${box.path}/work')..createSync();
    final ok = program('ok', 'cat > /dev/null\necho "\$3" >> ${seen.path}\nprintf proofbytes > "\$3"\necho "PROVE_OK zk=on"');
    final first = await qrProve(const {'a': 1}, program: ok, work: work);
    final second = await qrProve(const {'a': 1}, program: ok, work: work);
    expect(String.fromCharCodes(first), 'proofbytes');
    expect(second, first);
    final paths = seen.readAsLinesSync();
    expect(paths.length, 2);
    final folders = [for (final p in paths) File(p).parent];
    for (final d in folders) {
      expect(d.parent.path, work.path);
      expect(d.path.substring(work.path.length + 1), startsWith('shear-proof-'));
      expect(d.existsSync(), isFalse, reason: 'the folder is removed');
    }
    expect(folders[0].path, isNot(folders[1].path), reason: 'a folder a call, with a name the system chose');
    expect(work.listSync(), isEmpty, reason: 'nothing is left in the work folder');
  });

  test('a program that never reads its inputs and never ends is stopped at the time limit', () async {
    final pidFile = File('${box.path}/pid');
    final hang = program('hang', 'echo \$\$ > ${pidFile.path}\nexec sleep 30');
    final work = Directory('${box.path}/work')..createSync();
    // More than a pipe holds, so the write itself waits on a program that does not read.
    final inputs = {'pad': 'x' * (1 << 20)};
    final clock = Stopwatch()..start();
    await expectLater(qrProve(inputs, program: hang, work: work, timeout: const Duration(seconds: 2)), fails('qr_prover_failed'));
    expect(clock.elapsed, lessThan(const Duration(seconds: 12)), reason: 'the time limit covers the write, not only the wait');
    final pid = pidFile.readAsStringSync().trim();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(Directory('/proc/$pid').existsSync(), isFalse, reason: 'the program is stopped');
    expect(work.listSync(), isEmpty);
  }, timeout: const Timeout(Duration(seconds: 50)));

  test('a program that ends without reading its inputs is a failure, not a crash', () async {
    final quit = program('quit', 'exit 3');
    await expectLater(qrProve({'pad': 'x' * (1 << 20)}, program: quit, work: box), fails('qr_prover_failed'));
  });

  test('a proof larger than any proof is refused, and so is none at all', () async {
    final work = Directory('${box.path}/work')..createSync();
    final big = program('big', 'cat > /dev/null\nhead -c ${qrProverMaxProofBytes + 1} /dev/zero > "\$3"\necho "PROVE_OK zk=on"');
    await expectLater(qrProve(const {'a': 1}, program: big, work: work), fails('qr_prover_failed'));
    final none = program('none', 'cat > /dev/null\necho "PROVE_OK zk=on"');
    await expectLater(qrProve(const {'a': 1}, program: none, work: work), fails('qr_prover_failed'));
    final most = program('most', 'cat > /dev/null\nhead -c $qrProverMaxProofBytes /dev/zero > "\$3"\necho "PROVE_OK zk=on"');
    expect((await qrProve(const {'a': 1}, program: most, work: work)).length, qrProverMaxProofBytes);
    expect(work.listSync(), isEmpty);
  });

  test('the bytes of the inputs the wallet wrote are cleared once the program has them, and when it fails', () async {
    final got = File('${box.path}/got');
    final ok = program('ok', 'cat > ${got.path}\nprintf proofbytes > "\$3"\necho "PROVE_OK zk=on"');
    Uint8List? sent;
    await qrProve(const {'secret': 'abcdef'}, program: ok, work: box, cleared: (b) => sent = b);
    expect(got.readAsStringSync(), '{"secret":"abcdef"}', reason: 'the program was handed the inputs whole');
    expect(sent, isNotNull);
    expect(sent!.length, '{"secret":"abcdef"}'.length);
    expect(sent!.every((b) => b == 0), isTrue, reason: 'no byte of the inputs is left in the buffer');

    final refuse = program('refuse', 'cat > /dev/null\necho WITNESS_REFUSED\nexit 1');
    sent = null;
    await expectLater(qrProve(const {'secret': 'abcdef'}, program: refuse, work: box, cleared: (b) => sent = b), fails('qr_prover_refused'));
    expect(sent!.every((b) => b == 0), isTrue);
  });
}
