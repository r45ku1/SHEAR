// The wallet's own prover on the new chain (order C-1141): the Binius64 program built from
// crypto/native/qr/binius-spend, run as a separate process for one proof. Proving runs in that
// process, off the UI thread. The inputs hold the spend secret, so they are written to the
// program's standard input (named `-`, the same on every operating system) and never to a file;
// the proof is public and comes back in a file, in a folder made for that one proof and
// removed with it.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'qr_suite.dart';

/// The pinned code rate (1/8) and the proof's hash, as the node's verifier takes them.
const int qrProverLogInvRate = 3;
const String qrProverSuite = 'sha384';

/// No proof of any shape is larger than this (crypto/qr/binius.js).
const int qrProverMaxProofBytes = 655360;

/// How the program is told to read its inputs from its standard input. One name on every
/// operating system: Windows has no /dev/stdin.
const String qrProverStdin = '-';

/// A proof that has not come after this long is given up, and the program is stopped.
const Duration qrProverTimeout = Duration(minutes: 10);

/// Where the program sits beside the wallet for this operating system. `libDir` is the folder
/// of the wallet's own native library (Android: the APK's native library folder).
String qrProverBundledPath({required String operatingSystem, required String exeDir, String? libDir}) {
  switch (operatingSystem) {
    case 'windows':
      return '$exeDir\\shear-qr-binius-spend.exe';
    case 'android':
      return '${libDir ?? ''}/libshear_qr_prover.so';
    default:
      return '$exeDir/lib/shear-qr-binius-spend';
  }
}

/// On Android the program is carried as a native library, the one place an app may run a
/// program from. Its folder is read from where the wallet's own library is loaded.
String? qrAndroidLibDir({String maps = '/proc/self/maps'}) {
  try {
    for (final line in File(maps).readAsLinesSync()) {
      final at = line.indexOf('/');
      if (at < 0) continue;
      final path = line.substring(at).trim();
      if (path.endsWith('/libshear_qr_wallet.so') || path.endsWith('/libapp.so') || path.endsWith('/libflutter.so')) {
        return path.substring(0, path.lastIndexOf('/'));
      }
    }
  } catch (_) {}
  return null;
}

/// The program to run: a debug or test run may name one with SHEAR_QR_PROVER; otherwise the
/// bundled one. Null when there is none.
String? qrProverPath() {
  const release = bool.fromEnvironment('dart.vm.product');
  final named = release ? null : Platform.environment['SHEAR_QR_PROVER'];
  if (named != null && named.isNotEmpty) return File(named).existsSync() ? named : null;
  final exeDir = File(Platform.resolvedExecutable).parent.path;
  final path = qrProverBundledPath(
    operatingSystem: Platform.operatingSystem,
    exeDir: exeDir,
    libDir: Platform.isAndroid ? qrAndroidLibDir() : null,
  );
  return File(path).existsSync() ? path : null;
}

/// Prove one statement. `inputs` is the circuit's input file as crypto/qr/spend_export.js names
/// it (public half and witness). Returns the proof bytes. Throws QrError: qr_prover_missing when
/// the wallet has no program, qr_prover_refused when the program says the witness does not hold,
/// qr_prover_failed for anything else.
///
/// The proof is written in a folder made for this call alone, with a name the system chose and
/// only this user may open, under `work` (the wallet's cache folder; the system's temporary
/// folder when none is named). The folder is removed when the call ends, however it ends. The
/// time limit covers the whole run, the write of the inputs included, and the program is stopped
/// when the call ends. The bytes of the inputs the wallet wrote are cleared once written;
/// `cleared` is handed that buffer afterwards (for a test to look at).
Future<Uint8List> qrProve(Map<String, Object?> inputs, {String? program, Directory? work, Duration timeout = qrProverTimeout, void Function(Uint8List)? cleared}) async {
  final bin = program ?? qrProverPath();
  if (bin == null) throw QrError('qr_prover_missing');
  final witness = Uint8List.fromList(utf8.encode(jsonEncode(inputs)));
  Directory? dir;
  Process? started;
  try {
    final Process p;
    final File out;
    try {
      dir = (work ?? Directory.systemTemp).createTempSync('shear-proof-');
      out = File('${dir.path}${Platform.pathSeparator}proof.bin');
      p = started = await Process.start(bin, ['prove', qrProverStdin, out.path, '$qrProverLogInvRate', qrProverSuite]);
    } catch (_) {
      throw QrError('qr_prover_failed');
    }
    final said = p.stdout.transform(utf8.decoder).join();
    final err = p.stderr.transform(utf8.decoder).join();
    // The write waits on a program that does not read, so it is inside the time limit too. A
    // program that ends before it has read everything breaks the pipe: its exit code and its
    // words say what happened, the broken write says nothing more.
    Future<({int code, String text})> run() async {
      try {
        p.stdin.add(witness);
        await p.stdin.close();
      } catch (_) {}
      final code = await p.exitCode;
      return (code: code, text: '${await said}${await err}');
    }

    final done = await run().timeout(timeout, onTimeout: () => (code: -1, text: ''));
    if (done.text.contains('WITNESS_REFUSED')) throw QrError('qr_prover_refused');
    if (done.code != 0 || !done.text.contains('PROVE_OK zk=on')) throw QrError('qr_prover_failed');
    // The size is asked before a byte is read: a file that is no proof is never taken in.
    final int size;
    try {
      size = out.lengthSync();
    } catch (_) {
      throw QrError('qr_prover_failed');
    }
    if (size == 0 || size > qrProverMaxProofBytes) throw QrError('qr_prover_failed');
    final proof = await out.readAsBytes();
    if (proof.length != size) throw QrError('qr_prover_failed');
    return proof;
  } finally {
    witness.fillRange(0, witness.length, 0);
    cleared?.call(witness);
    // Ended or not: a program still running is stopped, by a signal it cannot refuse.
    started?.kill(ProcessSignal.sigkill);
    try {
      dir?.deleteSync(recursive: true);
    } catch (_) {}
  }
}
