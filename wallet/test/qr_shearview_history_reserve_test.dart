// Shearview History for the Reserve (Owner addendum C-1269): a Vortex lock (a lock transaction,
// item kind 1), a stake claim (a Reserve action of mode claim, item kind 4) and a lock withdrawal
// (a Reserve action of mode withdraw) are each a row with their own kind and amount, named by the
// digest the chain gives the transaction, and a tap opens their Advanced / raw Tx detail
// (qr_shearview_history_waiting_test.dart: what waits for its block).
//
// Over the shared vector chain (crypto/vectors/qr_wallet_lock.json): two lock transactions, two
// votes and a claim of one period, then after the epoch a withdrawal and a second claim. Two
// builds of the vector are never mined (a claim of the larger lock, a withdrawal with a note in).
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_block.dart';
import 'package:shear_wallet/qr/qr_header_check.dart';
import 'package:shear_wallet/qr/qr_history.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_note_seal.dart' show qrDeliveryKeys, qrSealNote;
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_reserve.dart';
import 'package:shear_wallet/qr/qr_reserve_build.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/qr/qr_wire.dart';
import 'package:shear_wallet/shear_units.dart';

void main() {
  final skip = Platform.environment['SHEAR_QR_WALLET_LIB'] == null ? 'needs the wallet native library (SHEAR_QR_WALLET_LIB)' : null;
  final v = jsonDecode(File('../crypto/vectors/qr_wallet_lock.json').readAsStringSync()) as Map<String, dynamic>;
  final blocks = (v['blocks'] as List).cast<Map<String, dynamic>>();
  final stages = (v['stages'] as List).cast<Map<String, dynamic>>();
  final seed = qrHexBytes(v['seed']);
  final book = qrHexBytes(v['book']);
  // Every build of the vector, by name, with the height of the stage it was built at.
  final builds = <String, ({int at, Map<String, dynamic> b})>{
    for (final s in stages)
      for (final b in ((s['builds'] as List?) ?? const []).cast<Map<String, dynamic>>()) b['name'] as String: (at: s['height'] as int, b: b),
  };
  const mined = ['two locks of pi SHE', 'one lock of 5.17 SHE', 'vote up: a lock of pi SHE, its tag', 'vote down: the lock of 5.17 SHE, its second tag', 'claim one period: a lock of pi SHE, no note in', 'withdraw: a lock of pi SHE', 'claim the next period'];
  const never = ['claim one period: the lock of 5.17 SHE', 'withdraw: the lock of 5.17 SHE, with a note in'];

  QrWalletLedger fresh() => QrWalletLedger(keys: QrWalletKeys.fromSeed(seed), codes: QrPrivateCodes.fresh(birth: 0), reserve: qrReserveRegtest, book: book);
  void readTo(QrWalletLedger ledger, int height) {
    for (var h = ledger.height + 1; h <= height; h++) {
      final r = ledger.addBlock(h, qrHexBytes(blocks[h - 1]['header']), qrWireDecode(qrHexBytes(blocks[h - 1]['served'])));
      expect(r.reason, isNull, reason: 'block $h');
    }
  }

  List<QrHistoryRow> named(List<QrHistoryRow> rows, String digest) => [for (final r in rows) if (r.digest != null && qrHexOf(r.digest!) == digest) r];

  // What each build's row says it moved: a lock what it locked, a stake claim the locked return
  // the chain minted, a withdrawal the lock's unit it gave back. A vote moves nothing: its row has
  // no amount, and its levy is shown once, as the levy line.
  BigInt? amountOf(Map<String, dynamic> b) {
    if (b['kind'] == 'lock') return qrLockUnits[b['unit'] as int] * BigInt.from(b['locks'] as int);
    if (b['mode'] == 'vote') return null;
    return BigInt.parse(b['mint'] as String);
  }

  String kindOf(Map<String, dynamic> b) => switch (b['kind'] == 'lock' ? 'lock' : b['mode']) {
        'lock' => 'Vortex lock',
        'claim' => 'Stake claim',
        'withdraw' => 'Lock withdrawal',
        _ => 'Vote',
      };

  test('each Vortex lock, stake claim, lock withdrawal and vote that landed is one History row with its own kind, amount, levy and the chain\'s digest', () {
    final ledger = fresh();
    readTo(ledger, blocks.length);
    final rows = qrHistoryRows(ledger);
    for (final name in mined) {
      final b = builds[name]!.b;
      final got = named(rows, b['digest'] as String);
      expect(got.length, 1, reason: '$name: one row, under the digest the chain gives it');
      final r = got.single;
      expect(r.kind, kindOf(b), reason: name);
      expect(r.amount, amountOf(b), reason: name);
      expect(r.fee, BigInt.parse(b['fee'] as String), reason: '$name: the levy the wallet paid');
      expect(r.height, greaterThan(builds[name]!.at), reason: '$name: mined after it was built');
      expect(r.timeMs, isNotNull);
      final title = qrHistoryTitle(r, tip: ledger.height);
      expect(title, contains('h=${r.height}'));
      expect(title, contains(kindOf(b)));
      final fee = sheText(BigInt.parse(b['fee'] as String));
      final amount = amountOf(b);
      if (amount != null) {
        expect(title, contains('${sheText(amount)} SHE'));
      } else {
        // A vote: the title names no figure at all (no dash either), and the levy is its one line.
        expect(title, endsWith('  $kQrHistoryVote'), reason: title);
        expect(title, isNot(contains(fee)), reason: title);
        expect(title, isNot(contains(kSheUnknown)), reason: title);
        expect(qrHistorySubtitle(r), endsWith('levy $fee SHE'));
        final raw = qrHistoryRawHeader(r, tip: ledger.height);
        expect(RegExp(RegExp.escape(fee)).allMatches(raw.split('\n').where((l) => !l.startsWith('note')).join('\n')).length, 1, reason: raw);
        expect(raw, isNot(contains('amount ')), reason: raw);
      }
    }
    for (final name in never) {
      expect(named(rows, builds[name]!.b['digest'] as String), isEmpty, reason: '$name was never mined: no row');
    }
    expect(rows.where((r) => r.kind == kSheUnknown), isEmpty, reason: 'every row of a chain read from its start knows its kind');
  }, skip: skip);

  test('the raw Tx detail of a lock, a stake claim and a withdrawal names its digest, height and kind', () {
    final ledger = fresh();
    readTo(ledger, blocks.length);
    final rows = qrHistoryRows(ledger);
    for (final name in ['two locks of pi SHE', 'claim one period: a lock of pi SHE, no note in', 'withdraw: a lock of pi SHE']) {
      final b = builds[name]!.b;
      final r = named(rows, b['digest'] as String).single;
      final raw = qrHistoryRawHeader(r, tip: ledger.height);
      expect(raw, contains(b['digest'] as String), reason: name);
      expect(raw, matches(RegExp('height\\s+${r.height}\\b')), reason: raw);
      expect(raw, contains('kind        ${kindOf(b)}'), reason: raw);
      expect(raw, contains('levy        ${sheText(BigInt.parse(b['fee'] as String))} SHE'), reason: raw);
    }
  }, skip: skip);

  test('a landing mode is refused off a Reserve item or outside 1..3', () {
    final keys = QrWalletKeys.fromSeed(seed);
    final ledger = fresh();
    readTo(ledger, blocks.length);
    final saved = jsonDecode(jsonEncode(ledger.snapshot().toJson())) as Map<String, dynamic>;
    final landings = (saved['landings'] as List).cast<Map<String, dynamic>>();
    final lock = landings.indexWhere((l) => l['kind'] == qrKindLock);
    final reserve = landings.indexWhere((l) => l['kind'] == qrKindReserve);
    expect(lock, isNonNegative);
    expect(reserve, isNonNegative);
    expect(landings[lock].containsKey('mode'), isFalse, reason: 'only a Reserve item has a mode');
    expect(landings[reserve]['mode'], inInclusiveRange(1, 3));
    expect(() => QrLedgerSnapshot.fromJson(saved, keys), returnsNormally);
    for (final (at, mode) in [(lock, 2), (reserve, 4), (reserve, 0), (reserve, '2')]) {
      final bent = jsonDecode(jsonEncode(saved)) as Map<String, dynamic>;
      ((bent['landings'] as List)[at] as Map)['mode'] = mode;
      expect(() => QrLedgerSnapshot.fromJson(bent, keys), throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'qr_state_shape')), reason: 'landing $at mode $mode');
    }
  }, skip: skip);

  // The block after the ledger's tip, with these items, made on the ledger itself (it holds the
  // note and lock trees the block's roots come from) and read by it. `prev` is its tip's header.
  final g = v['genesis'] as Map<String, dynamic>;
  final genesis = QrChainPoint(id: qrHexBytes(g['id']), height: g['height'] as int, bits: g['bits'] as int, timeMs: BigInt.parse(g['timeMs'] as String));
  Uint8List mine(QrWalletLedger ledger, Uint8List prev, List<Map<String, Object?>> items) {
    final height = ledger.height + 1;
    final body = <Object?>[
      for (final w in items) <String, Object?>{'kind': w['kind'], 'core': w['core'], 'cts': w['cts']},
    ];
    final empty = qrH('emptyLeaf', const <Uint8List>[]);
    final roots = qrTierRoots(body, null, empty);
    final template = <String, Object>{
      'coreRoot': roots.core,
      'deliveryRoot': roots.delivery,
      'proofRoot': roots.proof,
      'noteRoot': ledger.tree.rootWith([
        for (final t in qrPrunedTxNotes(body))
          for (final n in t) n.cm,
      ]),
      'claimRoot': ledger.claimTree.rootWith(const []),
      'lockRoot': ledger.locks.rootWith(ledger.locks.plan(height, body, ledger.keys)),
      'dagRoot': empty,
      'nextRoot': empty,
      'seatRoot': empty,
      'items': BigInt.from(body.length),
      'nullifiers': BigInt.zero,
      'claimNullifiers': BigInt.zero,
      'bytes': BigInt.zero,
    };
    final coinbase = <String, Object>{'commitment': Uint8List(qrDigestLen), 'tier': 0, 'feeBps': 0};
    final served = <String, Object>{
      'coinbase': coinbase,
      'template': template,
      'body': <String, Object>{'items': body, 'proofRoot': empty},
      'credits': const <Object>[],
    };
    final p = qrDecodeHeader(prev);
    final parent = QrChainPoint(id: qrHeaderId(prev), height: height - 1, bits: p.bits, timeMs: p.timeMs);
    final header = Uint8List(qrHeaderLen);
    final d = ByteData.sublistView(header);
    d.setUint32(0, qrHeaderVersion, Endian.little);
    header.setRange(4, 52, parent.id);
    header.setRange(52, 100, qrBodyRootFrom(template, qrCoinbaseDigest(coinbase)));
    d.setUint64(100, (parent.timeMs + BigInt.from(90000)).toInt(), Endian.little);
    d.setUint32(108, qrBitsAfter(genesis, parent), Endian.little);
    final got = ledger.addBlock(height, header, served);
    expect(got.ok, isTrue, reason: 'block $height ${got.reason}');
    return header;
  }

  Uint8List u64(int n) => (ByteData(8)..setUint64(0, n, Endian.little)).buffer.asUint8List();

  // A note of `value` SHE for this wallet's main code, as another wallet's transaction makes it:
  // its commitment at `rho`, and its ciphertext sealed to this wallet.
  ({Uint8List cm, Uint8List ct}) noteFor(QrWalletKeys keys, BigInt value, Uint8List rho, int id) {
    final own = keys.address(0);
    final to = qrDeliveryKeys(keys.seed, 0);
    final r = Uint8List(32)
      ..[0] = id
      ..[1] = 0x77;
    return (
      cm: qrNoteCommit(value: value, asset: qrSheAsset, addr: own.addr, rho: rho, r: r),
      ct: qrSealNote(xPublic: to.xPublic, hqcPublic: to.hqcPublic, value: value, asset: qrSheAsset, d: own.d, r: r),
    );
  }

  Uint8List digest(int part, int id) => Uint8List(48)
    ..[0] = part
    ..[1] = id
    ..[47] = 0x3c;

  // A Reserve action of another wallet (mode 1 withdraw, 2 stake claim): its lock and its note in
  // are its own (nullifiers this wallet never made), and its note out pays `value` to this wallet.
  Map<String, Object?> otherReserve(QrWalletKeys keys, {required int mode, required BigInt value, required int id}) {
    final lockNf = digest(2, id), noteNf = digest(3, id);
    final note = noteFor(keys, value, qrReserveRho(lockNf, noteNf, 1), id);
    final core = BytesBuilder()
      ..add('QRV1'.codeUnits)
      ..add(digest(0, id))
      ..add(digest(1, id))
      ..add(lockNf)
      ..add(noteNf)
      ..add(mode == 1 ? Uint8List(48) : digest(4, id))
      ..add(note.cm)
      ..add(Uint8List(48))
      ..add(u64(1000))
      ..add(u64(1))
      ..add([mode, 0, 0]);
    return {'kind': qrKindReserve, 'core': core.toBytes(), 'cts': [note.ct]};
  }

  // A lock transaction of another wallet whose change note pays `value` to this wallet.
  Map<String, Object?> otherLock(QrWalletKeys keys, {required BigInt value, required int id}) {
    final nf0 = digest(1, id), nf1 = digest(2, id);
    final note = noteFor(keys, value, qrLockOutputRho(nf0, nf1, qrLockSlotCount), id);
    final core = BytesBuilder()
      ..add('QLK1'.codeUnits)
      ..add(digest(0, id))
      ..add(nf0)
      ..add(nf1);
    for (var j = 0; j < qrLockSlotCount; j++) {
      core.add(digest(0x20 + j, id));
    }
    core
      ..add(note.cm)
      ..add(u64(1000))
      ..add([1, 0]);
    return {'kind': qrKindLock, 'core': core.toBytes(), 'cts': [note.ct, Uint8List(qrDeliveryCtBytes)..[0] = id]};
  }

  test('a Reserve action of another wallet that pays this wallet is a payment in: the note it gets, no levy of its own; this wallet\'s own stake claim in the same block keeps its kind', () {
    final keys = QrWalletKeys.fromSeed(seed);
    final ledger = fresh();
    readTo(ledger, blocks.length);
    final tip = qrHexBytes(blocks.last['header']);
    // This wallet's own stake claim (its note in its own dummy, as every claim the wallet builds
    // with no coin), and in the same block another wallet's stake claim and withdrawal, each
    // paying its note out to this wallet.
    final due = ledger.locks.live.firstWhere(ledger.locks.claimDue);
    final claim = qrBuildReserve(ledger: ledger, mode: 'claim', lock: due.position, fee: BigInt.from(100), book: book);
    final five = BigInt.from(500000000000), two = BigInt.from(200000000000);
    final next = mine(ledger, tip, [claim.wireItem(Uint8List(0)), otherReserve(keys, mode: 2, value: five, id: 1), otherReserve(keys, mode: 1, value: two, id: 2)]);
    final h = ledger.height;
    final rows = qrHistoryRows(ledger);
    QrHistoryRow at(int item) => rows.singleWhere((r) => r.height == h && r.item == item);
    final own = at(0);
    expect(own.kind, kQrHistoryStakeClaim);
    expect(own.amount, claim.mint);
    expect(own.fee, BigInt.from(100));
    for (final (item, value) in [(1, five), (2, two)]) {
      final r = at(item);
      expect(r.kind, kQrHistoryReceived, reason: 'item $item: another wallet\'s Reserve action that pays this wallet');
      expect(r.amount, value, reason: 'item $item: the note this wallet gets, not a mint');
      expect(r.fee, isNull, reason: 'item $item: the levy is not this wallet\'s');
      expect(qrHistoryTitle(r, tip: h), contains('$kQrHistoryReceived  ${sheText(value)} SHE'));
      expect(qrHistorySubtitle(r), isNot(contains('levy')));
    }
    // The same class: another wallet's lock transaction whose change pays this wallet.
    mine(ledger, next, [otherLock(keys, value: two, id: 3)]);
    final r = qrHistoryRows(ledger).singleWhere((r) => r.height == ledger.height);
    expect(r.kind, kQrHistoryReceived);
    expect(r.amount, two);
    expect(r.fee, isNull);
    // And the rows are the same from the saved wallet state.
    final again = QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 0), reserve: qrReserveRegtest, book: book)
      ..restore(QrLedgerSnapshot.fromJson(jsonDecode(jsonEncode(ledger.snapshot().toJson())), keys));
    String line(QrHistoryRow r) => '${r.kind} ${r.amount} ${r.fee}';
    expect([for (final r in qrHistoryRows(again)) line(r)], [for (final r in qrHistoryRows(ledger)) line(r)]);
  }, skip: skip);

  test('the rows are the same from the saved wallet state as from the chain read', () {
    final ledger = fresh();
    readTo(ledger, blocks.length);
    final again = QrWalletLedger(keys: QrWalletKeys.fromSeed(seed), codes: QrPrivateCodes.fresh(birth: 0), reserve: qrReserveRegtest, book: book)
      ..restore(QrLedgerSnapshot.fromJson(jsonDecode(jsonEncode(ledger.snapshot().toJson())), QrWalletKeys.fromSeed(seed)));
    String line(QrHistoryRow r) => '${qrHistoryTitle(r, tip: ledger.height)} | ${qrHistorySubtitle(r)}';
    expect([for (final r in qrHistoryRows(again)) line(r)], [for (final r in qrHistoryRows(ledger)) line(r)]);
  }, skip: skip);
}
