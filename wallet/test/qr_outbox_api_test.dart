// The files of the outbox (shear_session.dart qrOutbox): one sealed file for each transaction beside the
// wallet file, with the wallet file's key; and how a node's answer to a hand-in is read (qr_outbox.dart).
//
// The last test also measures: four files of 473 KB with the real sealing, each padded to a full MiB.
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_outbox.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_lock.dart' show ShearLock, ShearLockKey;
import 'package:shear_wallet/shear_session.dart';

const _pw = 'test-pass-1';

Uint8List _random(int n) {
  final rng = Random(7);
  return Uint8List.fromList([for (var i = 0; i < n; i++) rng.nextInt(256)]);
}

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('qr-outbox-'));
  tearDown(() => dir.deleteSync(recursive: true));

  File store() => File('${dir.path}/session.json');
  final id = 'ab' * 48, other = 'cd' * 48;

  Future<ShearSession> session({int seed = 7}) async {
    final s = ShearSession(store: store());
    await s.loadOrCreate();
    s.identity = createIdentity(Uint8List.fromList(List<int>.filled(32, seed)));
    await s.setPassword(_pw);
    return s;
  }

  Future<ShearSession> unlocked(String password) async {
    final s = ShearSession(store: store());
    await s.loadOrCreate();
    await s.unlock(password);
    return s;
  }

  List<File> files() {
    final at = Directory('${store().resolveSymbolicLinksSync()}.sends');
    return at.existsSync() ? at.listSync().whereType<File>().toList() : const [];
  }

  test('rule 1: one sealed file for each transaction, whose name and content say nothing of it, read back by the wallet opened again', () async {
    final s = await session();
    final bytes = _random(5000);
    final hash = await s.qrOutbox.write(id, bytes);
    expect(hash, qrOutboxHash(bytes));
    final file = files().single;
    expect(file.path, isNot(contains(id)));
    expect(file.path, isNot(contains(hash)));
    final text = latin1.decode(file.readAsBytesSync());
    expect((jsonDecode(text.substring(0, text.indexOf('\n'))) as Map)['kind'], isNotNull);
    expect(text, isNot(contains(latin1.decode(bytes.sublist(0, 16)))));
    for (final told in [id, hash, base64Encode(bytes).substring(0, 40)]) {
      expect(text, isNot(contains(told)));
    }
    expect(store().readAsStringSync(), isNot(contains(base64Encode(bytes).substring(0, 40))));
    expect(await s.qrOutbox.read(id, hash), bytes);
    expect(await (await unlocked(_pw)).qrOutbox.read(id, hash), bytes);
  });

  test('rule 1: a file that is missing, damaged, of another transaction or of another hash gives no bytes', () async {
    final s = await session();
    final bytes = _random(5000), box = s.qrOutbox;
    final hash = await box.write(id, bytes);
    expect(await box.read(other, hash), isNull);
    expect(await box.read(id, qrOutboxHash(_random(3))), isNull);
    final file = files().single;
    final whole = file.readAsBytesSync();
    file.writeAsBytesSync(whole.sublist(0, whole.length ~/ 2));
    expect(await box.read(id, hash), isNull);
    final cut = whole.indexOf(0x0a);
    final head = jsonDecode(utf8.decode(whole.sublist(0, cut))) as Map<String, dynamic>;
    file.writeAsBytesSync([...utf8.encode(jsonEncode({...head, 'mac': base64Encode(Uint8List(16))})), ...whole.sublist(cut)]);
    expect(await box.read(id, hash), isNull);
    file.writeAsBytesSync([...whole.sublist(0, cut + 1), whole[cut + 1] ^ 1, ...whole.sublist(cut + 2)]);
    expect(await box.read(id, hash), isNull);
    file.writeAsBytesSync(whole.sublist(0, cut));
    expect(await box.read(id, hash), isNull);
    file.writeAsStringSync('');
    expect(await box.read(id, hash), isNull);
    file.writeAsBytesSync(whole);
    expect(await box.read(id, hash), bytes, reason: 'control');
  });

  test('PA-R16-1: the size of a file does not tell the kind of the transaction, and the bytes are kept as they are, not as text', () async {
    final s = await session();
    // About what a merge, a send, a lock and a claim of mined credit take.
    final sizes = [467000, 472000, 480000, 606000];
    final hashes = <String>[];
    for (final (i, n) in sizes.indexed) {
      hashes.add(await s.qrOutbox.write('${i}a' * 48, _random(n)));
    }
    final onDisk = {for (final f in files()) f.lengthSync()};
    expect(files(), hasLength(4), reason: 'control');
    expect(onDisk, hasLength(1));
    expect(onDisk.single, inInclusiveRange(1 << 20, (1 << 20) + 1024), reason: 'one MiB and a short head');
    for (final (i, n) in sizes.indexed) {
      expect(await s.qrOutbox.read('${i}a' * 48, hashes[i]), _random(n));
    }
  });

  test('PA-R16-1: one of more than a MiB is whole too, and takes the next full MiB', () async {
    final s = await session();
    for (final n in [(1 << 20) - 4, (1 << 20) - 3]) {
      final bytes = _random(n);
      final hash = await s.qrOutbox.write(id, bytes);
      expect(files().single.lengthSync() >> 20, n == (1 << 20) - 4 ? 1 : 2);
      expect(await s.qrOutbox.read(id, hash), bytes);
    }
  });

  test('PA-R16-1: a file of before the padding is read, also after a change of password', () async {
    final s = await session();
    final bytes = _random(5000);
    final hash = await s.qrOutbox.write(id, bytes);
    final key = ShearLockKey.fromWire(s.fileKeyForWorker)!;
    files().single.writeAsStringSync(jsonEncode(await ShearLock.sealWith({'bytes': base64Encode(bytes)}, key)));
    expect(await s.qrOutbox.read(id, hash), bytes);
    await s.setPassword('another-pass-2');
    expect(await s.qrOutbox.read(id, hash), bytes);
    expect(files().single.lengthSync(), greaterThan(1 << 20), reason: 'sealed again as they are now');
  });

  test('rule 1: a file is deleted by its transaction; one no record names is cleared once it is old', () async {
    final s = await session();
    final box = s.qrOutbox;
    await box.write(id, _random(10));
    await box.write(other, _random(20));
    await box.delete(id);
    expect(files(), hasLength(1));
    await box.delete(id);
    await box.keepOnly(const {});
    expect(files(), hasLength(1), reason: 'just written: another window may be about to name it');
    files().single.setLastModifiedSync(DateTime.now().subtract(const Duration(hours: 1)));
    await box.keepOnly({other});
    expect(files(), hasLength(1));
    await box.keepOnly(const {});
    expect(files(), isEmpty);
  });

  test('rule 1: after a change of password the bytes are still the wallet\'s, and the old password opens none', () async {
    final s = await session();
    final bytes = _random(5000);
    final hash = await s.qrOutbox.write(id, bytes);
    final before = files().single.readAsBytesSync();
    await s.setPassword('another-pass-2');
    expect(files().single.readAsBytesSync(), isNot(before));
    expect(await s.qrOutbox.read(id, hash), bytes);
    expect(await (await unlocked('another-pass-2')).qrOutbox.read(id, hash), bytes);
  });

  test('rule 2: a folder that cannot be written is a failed write, not a silent one', () async {
    final s = await session();
    File('${store().resolveSymbolicLinksSync()}.sends').writeAsStringSync('in the way');
    await expectLater(s.qrOutbox.write(id, _random(10)), throwsA(anything));
  });

  test('rule 2: a wallet that is not open writes and reads none', () async {
    final s = ShearSession(store: store());
    await s.loadOrCreate();
    await expectLater(s.qrOutbox.write(id, _random(10)), throwsA(anything));
    await expectLater(s.qrOutbox.read(id, 'ab' * 32), throwsA(anything));
  });

  test('rule 4: what a node\'s answer means for a transaction that may still land', () {
    for (final why in const ['mempool_conflict', 'stem_conflict', 'replace_named', 'double_spend', 'double_claim', 'lock_spent']) {
      expect(qrHandInWord(why), QrHandInWord.has, reason: why);
    }
    for (final why in const [
      'wallet_submit_rate', 'wallet_submit_off', 'node_halted', 'mempool_full', 'reserve_clock', 'reserve_waiting', 'claim_early',
      'reserve_rate_unknown', 'ballot_over_locks', 'reserve_live_locks', 'block_size_limit', 'block_bytes', 'spend_proof:verifier_error',
      'lock_proof:no_verifier', 'anchor_unknown', 'lock_anchor_unknown', 'reserve_epoch', 'a_reason_of_a_later_node', null,
    ]) {
      expect(qrHandInWord(why), QrHandInWord.later, reason: '$why');
    }
    for (final why in const [
      'malformed', 'tx_kind', 'levy_floor', 'levy_cap', 'nullifier_repeat', 'claim_nullifier_repeat', 'spend_proof:refused', 'lock_proof:proof_size',
      'batch_proof:no_proof', 'claim_proof:public_inputs', 'reserve_proof:refused', 'ballot_limit', 'replace_outputs', 'replace_output_repeat',
      'replace_levy', 'replace_limit',
    ]) {
      expect(qrHandInWord(why), QrHandInWord.never, reason: why);
    }
  });

  test('measure: four files of 473 KB with the real sealing', () async {
    final s = await session();
    final before = store().lengthSync();
    final bytes = _random(473 * 1024);
    final all = Stopwatch()..start();
    final each = <int>[];
    for (var i = 0; i < 4; i++) {
      final one = Stopwatch()..start();
      await s.qrOutbox.write('${i}a' * 48, bytes);
      each.add(one.elapsedMilliseconds);
    }
    all.stop();
    final sizes = [for (final f in files()) f.lengthSync()];
    // ignore: avoid_print
    print('outbox: 4 files of ${473 * 1024} bytes: $sizes bytes on disk, $each ms each, ${all.elapsedMilliseconds} ms in all; '
        'wallet file $before bytes before, ${store().lengthSync()} after');
    expect(sizes, hasLength(4));
    expect(sizes.toSet(), hasLength(1), reason: 'padded to a full MiB');
    expect(sizes.first, inInclusiveRange(1 << 20, (1 << 20) + 1024));
  });
}
