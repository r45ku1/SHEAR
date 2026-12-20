// The wallet reads its box of sealed share receipts at the pool (Owner ruling C-1174, the
// contract's part 4). The pool and the miner here are made from the contract: a box per worker
// tag with the pool's own numbers from 1, at most 256 receipts an answer, the header of every
// session in the page; a miner that seals to the wallet's pickup key. The shares go through the
// wallet ledger's own import, so "picked up" here means the ledger holds the share's secret.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_note_seal.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_share_pickup.dart';
import 'package:shear_wallet/qr/qr_share_pickup_box.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';

import 'qr_pickup_fakes.dart';

void main() {
  final skip = Platform.environment['SHEAR_QR_WALLET_LIB'] == null ? 'needs the wallet native library (SHEAR_QR_WALLET_LIB)' : null;
  const pool = 'https://pool.example';
  const tag = 'rig-01';
  final seed = pickupFill(32, 7);

  late QrWalletKeys keys;
  late QrDeliveryKeys pickup;
  late Uint8List claimTag;
  late QrWalletLedger ledger;
  late List<QrPickupCursor> saved;
  late int imports;
  setUp(() {
    if (skip != null) return;
    keys = QrWalletKeys.fromSeed(seed);
    pickup = qrPickupKeys(seed);
    claimTag = qrClaimKeyTag(qrClaimKeySecret(keys.sk));
    ledger = QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 1));
    saved = [];
    imports = 0;
  });

  Future<QrPickupRead> read(PickupBox box, QrPickupCursor? cursor, {String workerTag = tag, Uint8List? Function(QrDeliveryKeys keys, Uint8List header)? openSession, bool importFails = false}) =>
      qrPickupReadBox(
        fetch: box.fetch,
        poolAddress: pool,
        workerTag: workerTag,
        keys: pickup,
        claimTag: claimTag,
        cursor: cursor,
        import: (text) async {
          if (importFails) throw const FileSystemException('disk');
          imports += 1;
          ledger.importMinedShares(text);
        },
        saved: (c) async => saved.add(c),
        openSession: openSession ?? qrPickupSessionKey,
      );
  bool held(Uint8List secret) => ledger.shareSecret(qrShareCommit(claimTag, secret)) != null;
  Matcher refused(String reason) => throwsA(isA<QrError>().having((e) => e.reason, 'reason', reason));

  test('the address asked: the pool the user set, the worker tag, the number to read after, and nothing else', () {
    expect(qrPickupUri(pool, tag, 0).toString(), 'https://pool.example/api/miner/rig-01/receipts?after=0');
    expect(qrPickupUri('pool.example:8443', tag, 41).toString(), 'https://pool.example:8443/api/miner/rig-01/receipts?after=41');
    expect(qrPickupUri(pool, 'shear1notatag', 0), isNull);
    expect(qrPickupUri('http://pool.example', tag, 0), isNull, reason: 'no cleartext to a host off this device');
    expect(qrPickupUri('', tag, 0), isNull);
    expect(qrPickupUri(pool, tag, -1), isNull);
  });

  test('the shares a miner left are picked up: the ledger holds each secret, and the next read asks only for what is new', () async {
    final box = PickupBox('00000000000000aa');
    final miner = PickupMiner(claimTag, pickup, 1);
    await box.take(miner, 3);
    final first = await read(box, null);
    expect(first.shares, 3);
    expect(first.passed, 0);
    expect(first.dropped, isFalse);
    expect(first.cursor.box, '00000000000000aa');
    expect(first.cursor.next, 3);
    expect(miner.secrets.every(held), isTrue);
    expect(saved.last.next, 3, reason: 'the cursor is told once the page is imported');
    expect(box.asked.single.queryParameters, {'after': '0'});

    // Nothing new: one question after 3, nothing imported, the cursor stays.
    box.asked.clear();
    final was = imports;
    final again = await read(box, first.cursor);
    expect(again.shares, 0);
    expect(again.cursor.next, 3);
    expect(imports, was);
    expect(box.asked.single.queryParameters, {'after': '3'});

    // Two more shares, and a second run of the miner (a new session).
    await box.take(miner, 2);
    final second = PickupMiner(claimTag, pickup, 2);
    await box.take(second, 1);
    final more = await read(box, again.cursor);
    expect(more.shares, 3);
    expect(more.cursor.next, 6);
    expect(miner.secrets.every(held) && second.secrets.every(held), isTrue);
    // The cursor goes through the wallet file's form.
    final back = QrPickupCursor.fromJson(jsonDecode(jsonEncode(more.cursor.toJson())));
    expect(back!.box, more.cursor.box);
    expect(back.next, 6);
    for (final bad in [null, 4, {'box': 'xyz', 'next': 1}, {'box': '00000000000000aa', 'next': -1}, {'box': '00000000000000aa', 'next': '1'}, {'next': 1}]) {
      expect(QrPickupCursor.fromJson(bad), isNull, reason: '$bad');
    }
  }, skip: skip);

  test('a box longer than a page is read to its end, page by page, the cursor told after each', () async {
    final box = PickupBox('00000000000000ab');
    final miner = PickupMiner(claimTag, pickup, 3);
    await box.take(miner, 300);
    final got = await read(box, null);
    expect(got.shares, 300);
    expect(got.cursor.next, 300);
    expect([for (final u in box.asked) u.queryParameters['after']], ['0', '256']);
    expect([for (final c in saved) c.next], [256, 300]);
    expect(miner.secrets.every(held), isTrue);

    // Exactly one page: the wallet asks once more and finds nothing.
    final exact = PickupBox('00000000000000ac');
    await exact.take(PickupMiner(claimTag, pickup, 4), 256);
    final one = await read(exact, null);
    expect(one.shares, 256);
    expect([for (final u in exact.asked) u.queryParameters['after']], ['0', '256']);
  }, skip: skip);

  test('a box with another name is a new box: it is read from its start', () async {
    final box = PickupBox('00000000000000ad');
    final before = PickupMiner(claimTag, pickup, 5);
    await box.take(before, 5);
    final first = await read(box, null);
    expect(first.cursor.next, 5);

    // The pool started again: a new box, numbered from 1, with two shares.
    final fresh = PickupBox('00000000000000ae');
    final after = PickupMiner(claimTag, pickup, 6);
    await fresh.take(after, 2);
    final got = await read(fresh, first.cursor);
    expect(got.restarted, isTrue);
    expect(got.shares, 2);
    expect(got.cursor.box, '00000000000000ae');
    expect(got.cursor.next, 2);
    expect([for (final u in fresh.asked) u.queryParameters['after']], ['5', '0']);
    expect(after.secrets.every(held), isTrue);

    // A new box that holds nothing yet: the wallet stands at its start.
    final empty = PickupBox('00000000000000af');
    final none = await read(empty, got.cursor);
    expect(none.restarted, isTrue);
    expect(none.cursor.box, '00000000000000af');
    expect(none.cursor.next, 0);
    expect(saved.last.box, '00000000000000af');
  }, skip: skip);

  test('receipts the pool dropped before the wallet read them are told, and what is left is still picked up', () async {
    final box = PickupBox('00000000000000b0', ring: 4);
    final miner = PickupMiner(claimTag, pickup, 7);
    await box.take(miner, 10);
    final got = await read(box, null);
    expect(got.dropped, isTrue, reason: 'numbers 1 to 6 were dropped unread');
    expect(got.shares, 4);
    expect(got.cursor.next, 10);
    expect(miner.secrets.sublist(6).every(held), isTrue);
    expect(miner.secrets.sublist(0, 6).any(held), isFalse);
    // Read on from there with nothing dropped in between: not told again.
    await box.take(miner, 2);
    expect((await read(box, got.cursor)).dropped, isFalse);
  }, skip: skip);

  test('what is not this wallet\'s is passed over and never stops the read', () async {
    final box = PickupBox('00000000000000b1');
    final mine = PickupMiner(claimTag, pickup, 8);
    // Sealed to another wallet's pickup key (someone was handed this worker tag).
    final otherPickup = qrPickupKeys(pickupFill(32, 9));
    final foreign = PickupMiner(claimTag, otherPickup, 9);
    // Sealed to this wallet, but a share of another claim tag.
    final otherTag = qrClaimKeyTag(qrClaimKeySecret(QrWalletKeys.fromSeed(pickupFill(32, 9)).sk));
    final notMine = PickupMiner(otherTag, pickup, 10);

    await box.take(mine, 1);
    await box.take(foreign, 2);
    await box.take(notMine, 1);
    // A receipt changed in its body, and one of random bytes under a session the pool has a header of.
    final good = await mine.share();
    box.put(Uint8List.fromList(good)..[60] ^= 1);
    box.put(Uint8List.fromList([...mine.sid, ...pickupFill(104, 0x33)]));
    await box.take(mine, 1);

    final got = await read(box, null);
    expect(got.shares, 2);
    expect(got.passed, 5);
    expect(got.cursor.next, 7, reason: 'the wallet stands past all of them');
    expect(held(mine.secrets[0]) && held(mine.secrets[2]), isTrue);
    expect(held(mine.secrets[1]), isFalse, reason: 'the changed receipt gave nothing');
    for (final m in [foreign, notMine]) {
      for (final s in m.secrets) {
        expect(ledger.shareSecret(qrShareCommit(m.claimTag, s)), isNull);
      }
    }
  }, skip: skip);

  test('a header the pool gives under another session\'s name is not used', () async {
    final box = PickupBox('00000000000000b2');
    final mine = PickupMiner(claimTag, pickup, 12);
    final other = PickupMiner(claimTag, pickup, 13);
    await box.take(mine, 1);
    // The pool answers the session of `mine` with the header of `other`.
    box.change = (a) => a..['sessions'] = {qrHexOf(mine.sid): base64.encode(other.header)};
    // The pool's answer is out of form: the page is refused and the wallet stays where it stood.
    await expectLater(read(box, null), refused('qr_pickup_answer'));
    expect(held(mine.secrets.single), isFalse);
    expect(saved, isEmpty);
    // Once the pool gives the right header the share is picked up: nothing was passed for good.
    box.change = null;
    final got = await read(box, null);
    expect(got.shares, 1);
    expect(held(mine.secrets.single), isTrue);
  }, skip: skip);

  test('a receipt whose session header the pool does not give stops the page: the wallet does not stand past it', () async {
    final box = PickupBox('00000000000000b5');
    final mine = PickupMiner(claimTag, pickup, 11);
    final lost = PickupMiner(claimTag, pickup, 15);
    await box.take(mine, 2);
    // The pool holds the receipt of `lost` and no header of its session.
    box.put(await lost.share());
    await box.take(mine, 1);
    await expectLater(read(box, null), refused('qr_pickup_answer'));
    expect(imports, 0, reason: 'nothing of the page is imported');
    expect(saved, isEmpty, reason: 'the cursor stays');
    expect(mine.secrets.any(held), isFalse);
    // The pool gives the header after all: all four are picked up, the lost one too.
    box.sessions[qrHexOf(lost.sid)] = lost.header;
    final got = await read(box, null);
    expect(got.shares, 4);
    expect(got.passed, 0);
    expect(got.cursor.next, 4);
    expect(held(lost.secrets.single), isTrue);
  }, skip: skip);

  test('the same share left twice is one share', () async {
    final box = PickupBox('00000000000000b3');
    final miner = PickupMiner(claimTag, pickup, 14);
    final receipt = await miner.share();
    box.put(receipt, session: miner.header);
    box.put(receipt);
    final got = await read(box, null);
    expect(got.shares, 1, reason: 'one share, though two receipts carried it');
    expect(got.passed, 0);
    expect(imports, 1);
    expect(held(miner.secrets.single), isTrue);
    // And a later read of the same share from a new box changes nothing in the ledger.
    final before = jsonEncode(ledger.snapshot().toJson());
    final fresh = PickupBox('00000000000000b4')..put(receipt, session: miner.header);
    await read(fresh, got.cursor);
    expect(jsonEncode(ledger.snapshot().toJson()), before);
  }, skip: skip);

  test('the session keys a read opened are wiped when it ends, also when it ends in a fault', () async {
    final box = PickupBox('00000000000000b6');
    final one = PickupMiner(claimTag, pickup, 16), two = PickupMiner(claimTag, pickup, 17);
    await box.take(one, 2);
    await box.take(two, 1);
    final opened = <Uint8List>[];
    Uint8List? open(QrDeliveryKeys keys, Uint8List header) {
      final key = qrPickupSessionKey(keys, header);
      if (key != null) opened.add(key);
      return key;
    }

    final got = await read(box, null, openSession: open);
    expect(got.shares, 3);
    expect(opened.length, 2, reason: 'one key a session');
    expect(opened.every((k) => k.length == 32 && k.every((b) => b == 0)), isTrue, reason: 'no session key is left in memory');

    // A read the import fails in.
    opened.clear();
    await box.take(one, 1);
    await expectLater(read(box, got.cursor, openSession: open, importFails: true), throwsA(isA<FileSystemException>()));
    expect(opened.length, 1);
    expect(opened.single.every((b) => b == 0), isTrue);
  }, skip: skip);

  test('the opened body of a receipt is wiped once the share is taken out of it', () async {
    final miner = PickupMiner(claimTag, pickup, 18);
    final receipt = await miner.share();
    final bodies = <List<int>>[];
    Future<List<int>> open(SecretBox box, {required SecretKey secretKey, required List<int> aad}) async {
      final clear = await Chacha20.poly1305Aead().decrypt(box, secretKey: secretKey, aad: aad);
      bodies.add(clear);
      return clear;
    }

    final share = await qrPickupOpenReceipt(miner.key, miner.sid, receipt, open: open);
    expect(share, isNotNull);
    expect(share!.secret, miner.secrets.single);
    expect(share.commitment, qrShareCommit(claimTag, miner.secrets.single));
    expect(bodies.single.length, 80);
    expect(bodies.single.every((b) => b == 0), isTrue, reason: 'the secret is not left in the opened body');
    // A body of another length is wiped as well, and gives no share.
    bodies.clear();
    Future<List<int>> long(SecretBox box, {required SecretKey secretKey, required List<int> aad}) async {
      final clear = [...await Chacha20.poly1305Aead().decrypt(box, secretKey: secretKey, aad: aad), 1];
      bodies.add(clear);
      return clear;
    }

    expect(await qrPickupOpenReceipt(miner.key, miner.sid, receipt, open: long), isNull);
    expect(bodies.single.every((b) => b == 0), isTrue);
  }, skip: skip);

  test('a pool that does not answer with the box: nothing is imported and the cursor stays', () async {
    final box = PickupBox('00000000000000b5');
    final miner = PickupMiner(claimTag, pickup, 15);
    await box.take(miner, 2);
    // A pool that has no such address does not keep shares for pickup: that is told apart.
    box.status = 404;
    await expectLater(read(box, null), refused('qr_pickup_unsupported'));
    for (final status in [429, 500, 302, 401]) {
      box.status = status;
      await expectLater(read(box, null), refused('qr_pickup_no_answer'), reason: '$status');
    }
    box.status = 200;
    await expectLater(
      qrPickupReadBox(fetch: (_) async => throw const SocketException('down'), poolAddress: pool, workerTag: tag, keys: pickup, claimTag: claimTag, cursor: null, import: (_) async => imports += 1),
      refused('qr_pickup_no_answer'),
    );
    await expectLater(read(box, null, workerTag: 'shear1notatag'), refused('qr_pickup_address'));
    expect(imports, 0);
    expect(saved, isEmpty);
    expect(miner.secrets.any(held), isFalse);
  }, skip: skip);

  test('an answer that is not in the contract\'s form is refused whole: nothing of the page is imported', () async {
    final box = PickupBox('00000000000000b6');
    final miner = PickupMiner(claimTag, pickup, 16);
    await box.take(miner, 3);
    final changes = <String, Map<String, dynamic> Function(Map<String, dynamic>)>{
      'ok false': (a) => a..['ok'] = false,
      'no box': (a) => a..remove('box'),
      'a box name not 16 hex': (a) => a..['box'] = 'B6',
      'next not a number': (a) => a..['next'] = '3',
      'next not the last number': (a) => a..['next'] = 2,
      'next past the last number': (a) => a..['next'] = 9,
      'receipts not a list': (a) => a..['receipts'] = {},
      'a number that does not rise': (a) => a..['receipts'] = [(a['receipts'] as List)[1], (a['receipts'] as List)[0], (a['receipts'] as List)[2]],
      'a number at or under the cursor': (a) => a..['receipts'] = [{'seq': 0, 'receipt': ((a['receipts'] as List)[0] as Map)['receipt']}, ...(a['receipts'] as List).skip(1)],
      'a receipt of another length': (a) => a..['receipts'] = [{'seq': 1, 'receipt': base64.encode(pickupFill(119, 1))}, ...(a['receipts'] as List).skip(1)],
      'a receipt that is not base64': (a) => a..['receipts'] = [{'seq': 1, 'receipt': '***'}, ...(a['receipts'] as List).skip(1)],
      'a receipt that is not an object': (a) => a..['receipts'] = [7, ...(a['receipts'] as List).skip(1)],
      'sessions not an object': (a) => a..['sessions'] = [],
      'no oldest': (a) => a..remove('oldest'),
      'more than a page': (a) => a..['receipts'] = [for (var i = 1; i <= 257; i++) {'seq': i, 'receipt': ((a['receipts'] as List)[0] as Map)['receipt']}]..['next'] = 257,
    };
    for (final entry in changes.entries) {
      box.change = entry.value;
      await expectLater(read(box, null), refused('qr_pickup_answer'), reason: entry.key);
      expect(imports, 0, reason: entry.key);
      expect(saved, isEmpty, reason: entry.key);
    }
    // An empty answer whose number is not where the wallet stands, and a second new box in one read.
    final empty = PickupBox('00000000000000b7')..change = (a) => a..['next'] = 5;
    await expectLater(read(empty, null), refused('qr_pickup_answer'));
    var n = 0;
    final shifting = PickupBox('00000000000000b8')..change = (a) => a..['box'] = '00000000000000c${n++}';
    await expectLater(read(shifting, const QrPickupCursor('00000000000000b6', 3)), refused('qr_pickup_answer'));
    expect(miner.secrets.any(held), isFalse);

    // The same box, unchanged, is then read.
    box.change = null;
    expect((await read(box, null)).shares, 3);
  }, skip: skip);
}
