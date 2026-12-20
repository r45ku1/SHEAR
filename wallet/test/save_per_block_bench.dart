// combined-1120 save: the numbers behind the owner's target (a block save
// lands within 500 ms at 1,000 notes, on free cores and under a 2-core spin
// load). Not part of the suite (no _test suffix); run it by path:
//   SAVE_SIZES=16,100,400,1000 SAVE_TAG=idle flutter test test/save_per_block_bench.dart
// It prints one SAVE_BENCH line per size: file bytes, bytes written per block
// save, save ms (export + persist, as the GUI does per block), the longest
// stall of the calling isolate during a save, a 10-block burst, and the
// unlock split into the Argon2id run and the file load.
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_admit.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_lock.dart';
import 'package:shear_wallet/shear_session.dart';
import 'package:shear_wallet/shear_vault_reward.dart' show hiddenChangeNote;

import 'support/sealed_book.dart';
import 'support/scanned_book.dart';

const _pw = 'save-bench-pass-1';
const _nanos = 200000000;

final String _tag = Platform.environment['SAVE_TAG'] ?? 'idle';
final ShearIdentity _id = createIdentity();
final Uint8List _seed = seedOf(_id);
String? _dest;
final List<Map<String, dynamic>> _notes = [];

Future<List<Map<String, dynamic>>> _notesUpTo(int n) async {
  final dest = _dest!;
  final seed = _seed;
  Future<List<Map<String, dynamic>>> lane(int from, int to) => Isolate.run(() {
        final d20 = hash20FromAddress(dest)!;
        final base = admitPub(admitBaseScalar(seed));
        return [
          for (var i = from; i < to; i++)
            {
              ...hiddenChangeNote(_nanos, d20, spendSeed: seed, admitBase: base)!,
              'address': dest,
              'dest': dest,
              'kind': 'send',
              'nanos': _nanos,
              'spendSeed': seed,
              'verified': true,
              'height': 1 + (i % 8),
              'bodyProven': true,
            },
        ];
      });
  final have = _notes.length;
  if (n > have) {
    final mid = have + (n - have) ~/ 2;
    final parts = await Future.wait([lane(have, mid), lane(mid, n)]);
    _notes
      ..addAll(parts[0])
      ..addAll(parts[1]);
  }
  return _notes.sublist(0, n);
}

int _med(List<int> xs) => (List<int>.from(xs)..sort())[xs.length ~/ 2];
int _max(List<int> xs) => xs.reduce((a, b) => a > b ? a : b);

void _remember(ShearSession session, ShearLedger a) {
  session
    ..rememberedDests = a.exportedDests()
    ..rememberedStealth = a.exportStealthDests()
    ..rememberedOpenedProofs = a.exportOpenedProofs()
    ..rememberedNotes = a.exportNotesForSession()
    ..rememberedMerges = a.exportMergesForSession()
    ..rememberedNotesCovered = a.notesCovered
    ..rememberedTxs = [for (final t in a.transactions) if (t.kind != 'sample') t.toJson()];
}

Future<void> _bench(int count) async {
  final dir = Directory.systemTemp.createTempSync('shear-save-bench-');
  final session = ShearSession(store: File('${dir.path}/session.json'));
  await session.loadOrCreate();
  session.identity = _id;
  await session.setPassword(_pw);
  final pool = SealedNotePool();
  final a = ShearLedger(pool: pool)..bindIdentity(_id);
  pool.follow = a;
  a.spendSeed = _seed;
  a.autoConsolidate = false;
  _dest ??= a.allocateReceiveDest(_id.address, paymentCode: _id.paymentCode);
  a.rememberDest(_dest!);
  final notes = await _notesUpTo(count);
  for (final note in notes) {
    a.rememberNote(Map<String, dynamic>.from(note));
  }
  a.pinTestBook();
  var writes = 0;
  var written = 0;
  debugSessionPersistWriteHook = () async => writes++;
  _remember(session, a);
  await session.persist();

  // One block save, as the GUI does it: export, then persist, awaited here.
  final saveUs = <int>[];
  final stallUs = <int>[];
  final exportUs = <int>[];
  for (var i = 0; i < 7; i++) {
    session.rememberedSealedHeight = 1000 + i;
    // The longest gap between two turns of this isolate while the save runs.
    var worst = 0;
    var last = Stopwatch()..start();
    var run = true;
    Future<void> tick() async {
      while (run) {
        await Future<void>.delayed(Duration.zero);
        final us = last.elapsedMicroseconds;
        if (us > worst) worst = us;
        last = Stopwatch()..start();
      }
    }

    final ticking = tick();
    final sw = Stopwatch()..start();
    _remember(session, a);
    exportUs.add(sw.elapsedMicroseconds);
    await session.persist();
    saveUs.add(sw.elapsedMicroseconds);
    run = false;
    await ticking;
    stallUs.add(worst);
    written = session.store.lengthSync();
  }
  final fileBytes = session.store.lengthSync();

  // A burst: 10 blocks arrive while saves are in flight.
  writes = 0;
  final swBurst = Stopwatch()..start();
  final burst = <Future<void>>[];
  for (var i = 0; i < 10; i++) {
    session.rememberedSealedHeight = 2000 + i;
    _remember(session, a);
    burst.add(session.persist());
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  await Future.wait(burst);
  final burstUs = swBurst.elapsedMicroseconds;
  final burstWrites = writes;
  debugSessionPersistWriteHook = null;

  // Unlock: one Argon2id run, then the file load (read, decrypt, decode, apply).
  final env = Map<String, dynamic>.from(jsonDecode(session.store.readAsStringSync()) as Map);
  final argonUs = <int>[];
  final unlockUs = <int>[];
  for (var i = 0; i < 3; i++) {
    var sw = Stopwatch()..start();
    await Isolate.run(() => ShearLock.deriveKey(_pw, salt: base64Decode(env['salt'] as String)));
    argonUs.add(sw.elapsedMicroseconds);
    sw = Stopwatch()..start();
    final s2 = ShearSession(store: session.store);
    await s2.loadOrCreate();
    await s2.unlock(_pw);
    unlockUs.add(sw.elapsedMicroseconds);
    expect(s2.rememberedNotes, hasLength(count));
    expect(s2.rememberedSealedHeight, 2009);
  }
  final r = <String, Object>{
    'tag': _tag,
    'notes': count,
    'load': File('/proc/loadavg').existsSync() ? File('/proc/loadavg').readAsStringSync().split(' ').take(3).join(' ') : '',
    'fileBytes': fileBytes,
    'bytesWrittenPerBlockSave': written,
    'bytesPerNoteOnDisk': fileBytes ~/ count,
    'rowsWithRangeProof': session.rememberedNotes.where((n) => n.containsKey('rangeProof')).length,
    'export_ms_p50': _med(exportUs) / 1000,
    'save_ms_p50': _med(saveUs) / 1000,
    'save_ms_max': _max(saveUs) / 1000,
    'callerStall_ms_p50': _med(stallUs) / 1000,
    'callerStall_ms_max': _max(stallUs) / 1000,
    'burst10_writes': burstWrites,
    'burst10_ms_toLastLanded': burstUs / 1000,
    'argon_ms_p50': _med(argonUs) / 1000,
    'unlock_ms_p50': _med(unlockUs) / 1000,
    'unlockFileLoad_ms_p50': (_med(unlockUs) - _med(argonUs)) / 1000,
    'nativeCipher': ShearLock.nativeCipherAvailable,
  };
  // ignore: avoid_print
  print('SAVE_BENCH ${jsonEncode(r)}');
  dir.deleteSync(recursive: true);
}

void main() {
  final sizes = (Platform.environment['SAVE_SIZES'] ?? '16,100,400,1000').split(',').map(int.parse).toList();
  for (final n in sizes) {
    test('save bench [$_tag], $n notes', () => _bench(n), timeout: const Timeout(Duration(minutes: 60)));
  }
}
