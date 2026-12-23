// Pending change on Continuum (Owner report, 20 Dec 2026). Locking 25.85 SHE (5 locks of 5.17 SHE)
// spent the wallet's single 144,000 SHE note: Spendable fell to the rest at once (C-1223 P8: the
// notes of a transaction on its way are out of Spendable), and the 143,974.15 SHE coming back as
// change was shown nowhere until the block came. Now every transaction the wallet builds is kept
// from the moment its notes are held (the moment Spendable drops) as a transaction being sent
// (QrWalletController.handedTxs), and from the node's yes as a waiting transaction (waitingTxs;
// the Shearview History rows "waiting for block" read those, C-1269). Their change is one line
// under the Continuum figures: "Pending change: <amount> SHE · being sent", then "· waiting for
// block", or "· may still land" after a hand-in with no answer. The line is no figure: Spendable, Pending, Anchoring, Claimable and every other figure
// are the chain's alone, exactly as before (C-519). A refusal or a failed proof takes the line
// away in the same step that frees the notes. The line goes in the very
// round the block that holds the change is read, when the change is in Pending; it goes when the
// hold of the spent notes ends with no block (once none can hold it any more: qr_send_hold_test.dart).
// The records are in the wallet file: a wallet opened again before the block shows the line; one
// restored from its seed shows none, and the block then shows the change as Pending.
//
// Over the real QrWalletController and QrWalletSync, with blocks the test makes on a ledger of the
// wallet's own seed (the wallet's coins come from its own mined claims) and a stand-in node on the
// wallet's own machine; the Reserve actions over crypto/vectors/qr_wallet_lock.json.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/qr/qr_block.dart';
import 'package:shear_wallet/qr/qr_claim_build.dart';
import 'package:shear_wallet/qr/qr_header_check.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_networks.dart';
import 'package:shear_wallet/qr/qr_pending_change.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_reserve.dart';
import 'package:shear_wallet/qr/qr_reserve_build.dart';
import 'package:shear_wallet/qr/qr_send_panel.dart' show kQrSendLevy;
import 'package:shear_wallet/qr/qr_spend.dart' show qrBuildSpend;
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/shear_confirm_pie.dart' show ConfirmVortex;
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_ffi.dart' show qrWalletOpenLibrary;
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/qr/qr_wallet_sync.dart';
import 'package:shear_wallet/qr/qr_wire.dart';
import 'package:shear_wallet/she_figure.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';
import 'package:shear_wallet/shear_theme.dart';

import 'support/qr_test_chain.dart' show testStrangerItem;
import 'support/sealed_book.dart' show SealedBook, sealedNoteOn;

/// STEP 4 switch: the test through the real Continuum screen (lib/main.dart) runs once the
/// main.dart insertion (QrPendingChangeLine under the new-chain figures) is applied. Set this to
/// true then, or run with SHEAR_PC_SCREEN=1.
const bool kPendingChangeScreenTestOn = true;

final BigInt _she = BigInt.from(100000000000);
final BigInt _levy = BigInt.from(1000);
final BigInt _start = BigInt.from(1797574232000);
final QrNetwork _regtest = QrNetwork.regtest(genesisTimeMs: _start);
final Uint8List _book = _regtest.book;
final BigInt _now = _start + BigInt.from(30 * 86400000);

/// The chain the stand-in node serves: blocks made on ledgers that read every block (they hold
/// the note, claim and lock trees the next block's roots come from).
class _Chain {
  _Chain(this.ledgers, this.genesis);

  final List<QrWalletLedger> ledgers;
  final QrChainPoint genesis;
  final List<({Uint8List header, Object? served})> blocks = [];

  QrWalletLedger get maker => ledgers.first;
  int get height => blocks.length;

  QrChainPoint get _tip {
    if (blocks.isEmpty) return genesis;
    final h = qrDecodeHeader(blocks.last.header);
    return QrChainPoint(id: qrHeaderId(blocks.last.header), height: blocks.length, bits: h.bits, timeMs: h.timeMs);
  }

  /// The next block: these credits and these transaction items (their public halves) in it, on
  /// the schedule, its header linked to the tip.
  void add({List<Map<String, Object>> credits = const [], List<Map<String, Object?>> items = const []}) {
    final height = blocks.length + 1;
    final empty = qrH('emptyLeaf', const <Uint8List>[]);
    final body = <Object?>[
      for (final w in items) <String, Object?>{'kind': w['kind'], 'core': w['core'], 'cts': w['cts']},
    ];
    final roots = qrTierRoots(body, null, empty);
    final notes = [for (final t in qrPrunedTxNotes(body)) for (final n in t) n.cm];
    final leaves = <Uint8List>[
      for (final c in credits) qrClaimLeaf(c['commitment'] as Uint8List, c['amount'] as BigInt),
    ];
    final template = <String, Object>{
      'coreRoot': roots.core,
      'deliveryRoot': roots.delivery,
      'proofRoot': roots.proof,
      'noteRoot': maker.tree.rootWith(notes),
      'claimRoot': maker.claimTree.rootWith(leaves),
      'lockRoot': maker.locks.rootWith(maker.locks.plan(height, body, maker.keys)),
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
      'credits': credits,
    };
    final parent = _tip;
    final header = Uint8List(qrHeaderLen);
    final d = ByteData.sublistView(header);
    d.setUint32(0, qrHeaderVersion, Endian.little);
    header.setRange(4, 52, parent.id);
    header.setRange(52, 100, qrBodyRootFrom(template, qrCoinbaseDigest(coinbase)));
    d.setUint64(100, (parent.timeMs + BigInt.from(90000)).toInt(), Endian.little);
    d.setUint32(108, qrBitsAfter(genesis, parent), Endian.little);
    for (final l in ledgers) {
      final got = l.addBlock(height, header, served);
      expect(got.ok, isTrue, reason: 'block $height ${got.reason}');
    }
    blocks.add((header: header, served: served));
  }

  void empty(int upTo) {
    while (height < upTo) {
      add();
    }
  }
}

class _Node implements QrWalletSource, QrWalletSubmitter {
  _Node(this.chain);
  final _Chain chain;
  final List<Map<String, Object?>> handed = [];
  QrSubmitAnswer answer = const QrSubmitAnswer(true, null);

  /// Asked inside the hand-in, before the node answers: the wallet holds the notes and has no
  /// waiting transaction for this one yet.
  void Function()? onSubmit;

  int get tip => chain.height;
  int _end(int from) => from + qrWalletRange - 1 < tip ? from + qrWalletRange - 1 : tip;

  @override
  Future<QrWalletStatus> hello() async => QrWalletStatus(tip, qrWalletRange, chain.genesis.timeMs);
  @override
  Future<List<Uint8List>> headers(int from) async => [for (var h = from; h <= _end(from); h++) chain.blocks[h - 1].header];
  @override
  Future<List<QrWalletBlock>> scan(int from) async => [for (var h = from; h <= _end(from); h++) QrWalletBlock(h, chain.blocks[h - 1].served, null)];
  @override
  Future<QrSubmitAnswer> submit(Map<String, Object?> item) async {
    onSubmit?.call();
    // A node that takes the hand-in and never answers it.
    if (silent) return Completer<QrSubmitAnswer>().future;
    if (answer.ok) handed.add(item);
    return answer;
  }

  bool silent = false;

  @override
  void close([String reason = 'done']) {}
}

String _hex(List<int> bytes) => bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

// A shares file of `n` shares of the wallet of `keys`: the text, and their commitments.
({String text, List<Uint8List> cms}) _shares(QrWalletKeys keys, int n, int tag) {
  final claimTag = qrClaimKeyTag(qrClaimKeySecret(keys.sk));
  final cms = <Uint8List>[];
  final lines = StringBuffer();
  for (var i = 0; i < n; i++) {
    final secret = Uint8List(32)
      ..[0] = i + 1
      ..[1] = tag;
    cms.add(qrShareCommit(claimTag, secret));
    lines.writeln(jsonEncode({'s': _hex(secret), 'commitment': _hex(cms.last)}));
  }
  return (text: lines.toString(), cms: cms);
}

/// A chain on which the wallet of `keys` holds one note of each of `notes` (exact units): block
/// 10 credits one share of each (and its claim levy), block 11 lands one claim of each, and the tip
/// is block 25, where an anchor holds them all: they are Spendable.
_Chain _chainWith(QrWalletKeys keys, List<BigInt> notes, {required QrChainPoint genesis, required Uint8List book, required QrReserveNet reserve, required BigInt levy}) {
  final file = _shares(keys, notes.length, 0x61);
  final maker = QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 0), reserve: reserve, book: book)..importMinedShares(file.text);
  final chain = _Chain([maker], genesis);
  chain.empty(9);
  chain.add(credits: [
    for (var i = 0; i < notes.length; i++) {'amount': notes[i] + levy, 'commitment': file.cms[i]},
  ]);
  chain.add(items: [
    for (var i = 0; i < notes.length; i++) qrBuildClaim(ledger: maker, fee: levy, book: book, positions: [i]).wireItem(Uint8List(0)),
  ]);
  chain.empty(25);
  return chain;
}

QrWalletController _controller(QrWalletSync sync, _Node node, {Future<void> Function(Map<String, Object?> state)? save, Object? handed}) => QrWalletController(
      sync: sync,
      nodes: () => [const QrNodeAddress('own', 30604, ownMachine: true)],
      connect: (_) async => node,
      save: save ?? (_) async {},
      handed: handed,
    );

QrWalletSync _freshSync(QrWalletKeys keys) =>
    QrWalletSync(ledger: QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 0), book: _book), genesis: _regtest.genesis, hash: (_) => null, nowMs: () => _now);

/// Every figure the wallet shows or a send reads, and the lines built from them.
Map<String, Object?> _figures(QrWalletController c) {
  final l = c.sync.ledger;
  return {
    'phase': c.phase,
    'height': l.height,
    'spendable': c.spendable,
    'pending': c.pending,
    'anchoring': c.anchoring,
    'claimable': c.claimable,
    'locked': c.locked,
    'claimableLeft': c.claimableLeft,
    'claimNext': c.claimNext,
    'locksFree': [for (final k in c.locksFree) k.position],
    'votesQueued': c.votesQueued,
    'spendableFigure': qrSpendableFigure(c),
    'anchoringLine': qrAnchoringLine(c),
    'pendingLine': qrPendingLine(c),
    'pendingEntries': qrPendingEntries(c),
    'claimableFigure': qrClaimableFigure(c),
    'ledger.spendable': l.spendable,
    'ledger.pending': l.pending,
    'ledger.anchoring': l.anchoring,
    'ledger.locked': l.locked,
    'ledger.claimable': l.claimable,
    'ledger.pendingByBlock': l.pendingByBlock.toString(),
  };
}

bool _holds(QrWalletController c, Uint8List cm) => c.sync.ledger.notes.any((n) => qrSameBytes(n.cm, cm));

Future<Uint8List> _prove(Map<String, Object?> inputs) async => Uint8List(0);

final BigInt _big = BigInt.from(144000) * _she;

void main() {
  // No silent skip (CA P3-4): the core of these cases runs in the wallet's native library. The run
  // opens it the way the app and the vector tests (qr_note_seal_vector_test.dart,
  // qr_link_vector_test.dart) open it, qrWalletOpenLibrary; without SHEAR_QR_WALLET_LIB the file
  // fails here, by name.
  setUpAll(() {
    expect(Platform.environment['SHEAR_QR_WALLET_LIB'], isNotNull,
        reason: 'SHEAR_QR_WALLET_LIB is not set: point it at the wallet native library (libshear_qr_wallet, crypto/native/qr/wallet). These cases do not skip without it.');
    qrWalletOpenLibrary();
  });
  final big517 = qrLockUnits[1];

  // The Owner's wallet: the 144,000 SHE note and smaller coins that cannot pay 25.85 SHE alone.
  // Here they are 15 SHE and 10 SHE.
  ({QrWalletKeys keys, _Chain chain, _Node node, QrWalletController c}) owner({int seed = 0x51, List<BigInt>? notes}) {
    final keys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = seed);
    final chain = _chainWith(keys, notes ?? [_big, BigInt.from(15) * _she, BigInt.from(10) * _she], genesis: _regtest.genesis, book: _book, reserve: _regtest.reserve, levy: _levy);
    final node = _Node(chain);
    return (keys: keys, chain: chain, node: node, c: _controller(_freshSync(keys), node));
  }

  Future<void> toTip(QrWalletController c) async {
    await c.round();
    expect(c.phase, QrWalletPhase.atTip);
  }

  Future<String> refusal(Future<Object?> f) async {
    try {
      await f;
    } on QrError catch (e) {
      return e.reason;
    }
    return 'done';
  }

  test('(a) the Owner\'s lock: 5 locks of 5.17 SHE in one transaction spend the 144,000 SHE note; Spendable is the chain\'s less that note, and the change is pending change', () async {
    final w = owner();
    await toTip(w.c);
    final all = _big + BigInt.from(25) * _she;
    expect(w.c.spendable, all, reason: 'control: three coins, all under an anchor');
    final pending0 = w.c.pending, anchoring0 = w.c.anchoring;
    expect(w.c.pendingChange, BigInt.zero);
    expect(w.c.waitingTxs, isEmpty);
    final change = _big - big517 * BigInt.from(5) - _levy;
    // While the lock is proved, before any node has it: Spendable has dropped and the line says the
    // change is being sent.
    QrHandedTx? building;
    String? lineWhileProving;
    BigInt? spendableWhileProving, pendingChangeWhileProving;
    List<QrHandedTx>? waitingWhileProving;
    // The Vortex panel hands in the count typed as one lock transaction (qr_vortex_panel.dart _lock).
    final made = await w.c.lock(
      locks: 5,
      unit: 1,
      fee: _levy,
      book: _book,
      prove: (inputs) {
        building = w.c.handedTxs.single;
        lineWhileProving = qrPendingChangeLineOf(w.c.handedTxs);
        spendableWhileProving = w.c.spendable;
        pendingChangeWhileProving = w.c.pendingChange;
        waitingWhileProving = w.c.waitingTxs;
        return _prove(inputs);
      },
    );
    expect(building!.state, QrHandedState.building);
    expect(building!.handedAt, building!.at, reason: 'no node has it yet: the height it was built at');
    expect(building!.change, change);
    expect(lineWhileProving, 'Pending change: ${sheText(change)} SHE · being sent');
    expect(spendableWhileProving, BigInt.from(25) * _she, reason: 'the same moment Spendable drops');
    expect(pendingChangeWhileProving, change);
    expect(waitingWhileProving, isEmpty, reason: 'History waits for the node\'s yes');
    expect(w.node.handed.length, 1, reason: 'five locks are one transaction');
    expect(made.spent.single.value, _big, reason: 'the 144,000 SHE note is the only coin that pays 25.85 SHE');
    expect(qrHexOf(building!.digest), qrHexOf(qrItemDigest(w.node.handed.single, _book)), reason: 'the digest is known from the build: the proof is not part of it');
    expect(made.change, change);
    // Spendable as before this order: the chain's less the note on its way, exact.
    expect(w.c.spendable, BigInt.from(25) * _she);
    expect(w.c.sync.ledger.spendable, all, reason: 'the chain has not spent the note yet');
    // The change is pending change, exact to the unit; Pending and Anchoring do not move.
    expect(w.c.pendingChange, change);
    expect(w.c.pendingChangeCount, 1);
    expect(w.c.pending, pending0);
    expect(w.c.anchoring, anchoring0);
    final t = w.c.waitingTxs.single;
    expect(w.c.handedTxs.single, same(t));
    expect(t.state, QrHandedState.waiting);
    expect(t.kind, 'lock');
    expect(t.change, change);
    expect(t.amount, big517 * BigInt.from(5), reason: 'what goes into the locks');
    expect(t.fee, _levy);
    expect(t.mint, BigInt.zero);
    expect(t.spent, [made.spent.single.position]);
    expect(t.lock, isNull);
    expect(t.at, 25);
    expect(t.handedAt, 25);
    expect(qrHexOf(t.digest), qrHexOf(qrItemDigest(w.node.handed.single, _book)), reason: 'the id the block\'s item will have');
    expect(t.notes.length, 1);
    expect(qrHexOf(t.notes.single), qrHexOf(Uint8List.fromList((made.circuit['change_cm'] as List).cast<int>())));
    expect(() => w.c.waitingTxs.add(t), throwsUnsupportedError, reason: 'the list is the wallet\'s own');
    expect(() => w.c.handedTxs.add(t), throwsUnsupportedError);
    expect(qrPendingChangeLineOf(w.c.handedTxs), 'Pending change: ${sheText(change)} SHE · waiting for block');
    w.c.dispose();
  });

  test('(b) a send: the change of the note it spends is pending change, Spendable and the other figures as before', () async {
    final w = owner(seed: 0x52);
    await toTip(w.c);
    final other = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x5e);
    final pending0 = w.c.pending, anchoring0 = w.c.anchoring;
    final amount = BigInt.from(20) * _she;
    final made = await w.c.send(to: qrMainPayCode(other, addressIndex: 0), amount: amount, fee: _levy, book: _book, prove: _prove);
    expect(made.spent.single.value, _big);
    final change = _big - amount - _levy;
    expect(w.c.spendable, BigInt.from(25) * _she);
    expect(w.c.pendingChange, change);
    expect(w.c.pending, pending0);
    expect(w.c.anchoring, anchoring0);
    final t = w.c.waitingTxs.single;
    expect([t.kind, t.amount, t.fee, t.change, t.mint, t.spent, t.lock], ['send', amount, _levy, change, BigInt.zero, [made.spent.single.position], null]);
    expect(qrHexOf(t.notes.single), qrHexOf(made.cms[1]), reason: 'the change output, not the payee\'s');
    expect(qrHexOf(t.digest), qrHexOf(qrItemDigest(w.node.handed.single, _book)));
    expect(qrHexOf(t.digest), qrHexOf(made.digest));
    w.c.dispose();
  });

  test('(c) the block with the lock is read: the pending change goes and Pending rises by exactly the change in the same round, never both and never neither', () async {
    final w = owner(seed: 0x53);
    await toTip(w.c);
    final made = await w.c.lock(locks: 5, unit: 1, fee: _levy, book: _book, prove: _prove);
    final change = made.change;
    final cm = w.c.waitingTxs.single.notes.single;
    final digest = w.c.waitingTxs.single.digest;
    final pending0 = w.c.pending!;
    final bad = <String>[];
    var landedSeen = 0, told = 0;
    void look() {
      told += 1;
      final landed = _holds(w.c, cm);
      final pc = w.c.pendingChange;
      final p = w.c.pending;
      if (landed) {
        landedSeen += 1;
        if (pc != BigInt.zero || p != pending0 + change || w.c.waitingTxs.isNotEmpty) bad.add('landed: pendingChange $pc, pending $p');
      } else {
        if (pc != change || p != pending0) bad.add('waiting: pendingChange $pc, pending $p');
      }
    }

    w.c.addListener(look);
    w.chain.add(items: [w.node.handed.single]);
    await w.c.round();
    w.c.removeListener(look);
    expect(bad, isEmpty, reason: 'at every notification exactly one of the two shows the change');
    expect(told, greaterThan(0));
    expect(landedSeen, told, reason: 'the first notification of the round already has the change in Pending');
    expect(w.c.pendingChange, BigInt.zero);
    expect(w.c.waitingTxs, isEmpty);
    expect(w.c.waitingLost, 0);
    expect(w.c.pending, pending0 + change, reason: 'the change is Pending, the chain\'s figure');
    expect(w.c.locked, big517 * BigInt.from(5));
    final landing = w.c.sync.ledger.landings.last;
    expect(qrHexOf(landing.digest!), qrHexOf(digest), reason: 'the waiting transaction names the digest its landing has');
    // It then moves as any coin: Anchoring at nine confirmations, Spendable under an anchor.
    w.chain.empty(26 + qrAnchorMinDepth - 1);
    await w.c.round();
    expect(w.c.anchoring, change);
    expect(w.c.pendingChange, BigInt.zero);
    w.chain.empty(26 + qrAnchorMinDepth - 1 + qrAnchorStep);
    await w.c.round();
    expect(w.c.spendable, change + BigInt.from(25) * _she);
    w.c.dispose();
  });

  test('(c2) the block with the send is read: the same in the same round', () async {
    final w = owner(seed: 0x54);
    await toTip(w.c);
    final other = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x5e);
    final made = await w.c.send(to: qrMainPayCode(other, addressIndex: 0), amount: _she, fee: _levy, book: _book, prove: _prove);
    final pending0 = w.c.pending!;
    final bad = <String>[];
    void look() {
      final landed = _holds(w.c, made.cms[1]);
      final pc = w.c.pendingChange;
      if (landed ? (pc != BigInt.zero || w.c.pending != pending0 + made.change) : (pc != made.change || w.c.pending != pending0)) bad.add('$landed $pc ${w.c.pending}');
    }

    w.c.addListener(look);
    w.chain.add(items: [w.node.handed.single]);
    await w.c.round();
    w.c.removeListener(look);
    expect(bad, isEmpty);
    expect(w.c.pending, pending0 + made.change);
    expect(w.c.pendingChange, BigInt.zero);
    w.c.dispose();
  });

  test('(d) the line shows from the hold; a failed proof takes it away in the same step that frees the note, and a hand-in with no answer, or refused, keeps both: never Spendable back with the line on, never the line gone with Spendable down', () async {
    final w = owner(seed: 0x55);
    await toTip(w.c);
    final before = _figures(w.c);
    final bad = <String>[];
    var told = 0;
    void look() {
      told += 1;
      final down = w.c.spendable != w.c.sync.ledger.spendable;
      final line = qrPendingChangeLineOf(w.c.handedTxs);
      if (down != (line != null)) bad.add('notification $told: Spendable ${w.c.spendable} of ${w.c.sync.ledger.spendable}, line $line');
    }

    w.c.addListener(look);
    final other = qrMainPayCode(QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x5e), addressIndex: 0);
    // The proof fails.
    expect(await refusal(w.c.lock(locks: 5, unit: 1, fee: _levy, book: _book, prove: (_) async => throw QrError('qr_prover_failed'))), 'qr_prover_failed');
    expect(told, 2, reason: 'told once when the note is held and the line shows, once when both go');
    expect(w.c.handedTxs, isEmpty);
    expect(w.c.pendingChange, BigInt.zero);
    expect(_figures(w.c), before, reason: 'the note is free again');
    expect(await refusal(w.c.send(to: other, amount: _she, fee: _levy, book: _book, prove: (_) async => throw QrError('qr_prover_failed'))), 'qr_prover_failed');
    expect(w.node.handed, isEmpty);
    expect(w.c.handedTxs, isEmpty);
    expect(_figures(w.c), before);
    // The node takes the hand-in and never answers: it may still land, so its note stays held.
    w.node.silent = true;
    var timedOut = false;
    try {
      await w.c.lock(locks: 5, unit: 1, fee: _levy, book: _book, prove: _prove, answerTimeout: const Duration(milliseconds: 50));
    } on TimeoutException {
      timedOut = true;
    }
    expect(timedOut, isTrue);
    w.node.silent = false;
    final lost = w.c.handedTxs.single;
    expect(lost.state, QrHandedState.unanswered);
    expect(w.c.waitingTxs, isEmpty, reason: 'no node is known to have it');
    expect(w.c.pendingChange, lost.change);
    expect(w.c.spendable, BigInt.from(25) * _she);
    expect(qrPendingChangeLineOf(w.c.handedTxs), 'Pending change: ${sheText(lost.change)} SHE · may still land');
    // The wallet dials again, and a send the node takes from another coin: the line on all through.
    await w.c.round();
    final made = await w.c.send(to: other, amount: _she, fee: _levy, book: _book, prove: _prove);
    expect(w.c.waitingTxs.single.change, made.change);
    expect(qrPendingChangeLineOf(w.c.handedTxs), 'Pending change: ${sheText(lost.change + made.change)} SHE · 2 transactions on their way');
    w.c.removeListener(look);
    expect(bad, isEmpty);
    w.c.dispose();
  });

  test('(d2) one transaction being sent and one waiting for its block: one line with their total, on their way', () async {
    final w = owner(seed: 0x5b);
    await toTip(w.c);
    final other = qrMainPayCode(QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x5e), addressIndex: 0);
    final send = await w.c.send(to: other, amount: BigInt.from(4) * _she, fee: _levy, book: _book, prove: _prove);
    final gate = Completer<void>();
    final locking = w.c.lock(
      locks: 5,
      unit: 1,
      fee: _levy,
      book: _book,
      prove: (inputs) async {
        await gate.future;
        return _prove(inputs);
      },
    );
    final change = _big - big517 * BigInt.from(5) - _levy;
    expect([for (final t in w.c.handedTxs) t.state], [QrHandedState.waiting, QrHandedState.building]);
    expect(w.c.waitingTxs.single.kind, 'send', reason: 'History lists the one the node took');
    expect(w.c.pendingChange, send.change + change);
    expect(w.c.pendingChangeCount, 2);
    expect(qrPendingChangeLineOf(w.c.handedTxs), 'Pending change: ${sheText(send.change + change)} SHE · 2 transactions on their way');
    gate.complete();
    await locking;
    expect([for (final t in w.c.handedTxs) t.state], [QrHandedState.waiting, QrHandedState.waiting]);
    expect(qrPendingChangeLineOf(w.c.handedTxs), 'Pending change: ${sheText(send.change + change)} SHE · 2 transactions waiting for block');
    w.c.dispose();
  });

  test('(e) a transaction that never lands: the line goes when the hold of its note ends (no block can hold it any more), and Spendable has the note again', () async {
    final w = owner(seed: 0x56);
    await toTip(w.c);
    final all = w.c.spendable!;
    final made = await w.c.lock(locks: 5, unit: 1, fee: _levy, book: _book, prove: _prove);
    // Built at 25 under the anchor after block 16; the one after block 24 has the same root, the next
    // one has a stranger's note.
    const last = 24 + qrAnchorMaxDepth;
    w.chain.add(items: [testStrangerItem(26)]);
    w.chain.empty(last);
    await w.c.round();
    expect(w.c.sync.ledger.height, last);
    expect(w.c.pendingChange, made.change, reason: 'still held at its last block');
    expect(w.c.spendable, all - _big);
    w.chain.add();
    await w.c.round();
    expect(w.c.pendingChange, BigInt.zero, reason: 'the hold ended: the line with it');
    expect(w.c.waitingTxs, isEmpty);
    expect(w.c.waitingLost, 0, reason: 'a hold that ends is no fault');
    expect(w.c.spendable, all, reason: 'the note is free again');
    w.c.dispose();
  });

  test('(f) two waiting transactions: one line with their total and how many', () async {
    final w = owner(seed: 0x57);
    await toTip(w.c);
    final lock = await w.c.lock(locks: 5, unit: 1, fee: _levy, book: _book, prove: _prove);
    final other = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x5e);
    final send = await w.c.send(to: qrMainPayCode(other, addressIndex: 0), amount: BigInt.from(4) * _she, fee: _levy, book: _book, prove: _prove);
    expect(send.spent.single.value, BigInt.from(10) * _she, reason: 'the next send takes another coin');
    final total = lock.change + send.change;
    expect(w.c.pendingChange, total);
    expect(w.c.pendingChangeCount, 2);
    expect([for (final t in w.c.waitingTxs) t.kind], ['lock', 'send']);
    expect(qrPendingChangeLineOf(w.c.handedTxs), 'Pending change: ${sheText(total)} SHE · 2 transactions waiting for block');
    // The block takes the send only: the lock's change is still pending change.
    w.chain.add(items: [w.node.handed[1]]);
    await w.c.round();
    expect(w.c.pendingChange, lock.change);
    expect(qrPendingChangeLineOf(w.c.handedTxs), 'Pending change: ${sheText(lock.change)} SHE · waiting for block');
    w.c.dispose();
  });

  test('(g) before the block, the wallet opened again keeps the line and the hold; restored from its seed it shows no line and the chain\'s whole sum; the block then shows the change as Pending', () async {
    final keys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x58);
    final chain = _chainWith(keys, [_big, BigInt.from(15) * _she, BigInt.from(10) * _she], genesis: _regtest.genesis, book: _book, reserve: _regtest.reserve, levy: _levy);
    final node = _Node(chain);
    Map<String, dynamic>? saved;
    final c = _controller(_freshSync(keys), node, save: (s) async => saved = jsonDecode(jsonEncode(s)) as Map<String, dynamic>);
    await toTip(c);
    final made = await c.lock(locks: 5, unit: 1, fee: _levy, book: _book, prove: _prove);
    expect(c.pendingChange, made.change, reason: 'control');
    await c.saveState();
    // Opened again from the wallet file.
    final reopened = _controller(
      QrWalletSync.resume(saved!, keys: keys, genesis: _regtest.genesis, hash: (_) => null, nowMs: () => _now, book: _book),
      node,
      handed: saved!['handed'],
    );
    await toTip(reopened);
    // Restored from the seed: the chain read from its start.
    final restored = _controller(_freshSync(keys), node);
    await toTip(restored);
    expect(reopened.waitingTxs, hasLength(1), reason: 'the wallet file has it');
    expect(qrPendingChangeLineOf(reopened.handedTxs), qrPendingChangeLineOf(c.handedTxs));
    expect(_figures(reopened), _figures(c));
    for (final x in [restored]) {
      expect(x.waitingTxs, isEmpty, reason: 'the seed does not know of it');
      expect(x.pendingChange, BigInt.zero);
      expect(qrPendingChangeLineOf(x.handedTxs), isNull);
      expect(x.spendable, c.sync.ledger.spendable, reason: 'nothing held: Spendable is the chain\'s whole sum');
      expect(x.pending, c.pending);
      expect(x.anchoring, c.anchoring);
      expect(x.claimable, c.claimable);
      expect(x.locked, c.locked);
    }
    chain.add(items: [node.handed.single]);
    for (final x in [c, reopened, restored]) {
      await x.round();
      expect(x.pendingChange, BigInt.zero);
      expect(x.pending, made.change, reason: 'the block shows the change as Pending, in every one of them');
    }
    for (final x in [c, reopened, restored]) {
      x.dispose();
    }
  });

  test('(i) every figure is the same whatever the records: being sent, waiting, or none; each is the ledger\'s own', () async {
    final w = owner(seed: 0x59);
    await toTip(w.c);
    final none = _figures(w.c);
    Map<String, Object?>? beingSent;
    w.node.onSubmit = () {
      expect(w.c.waitingTxs, isEmpty, reason: 'control: no waiting record before the node answers');
      expect(w.c.handedTxs.single.state, QrHandedState.building, reason: 'control');
      beingSent = _figures(w.c);
    };
    final made = await w.c.lock(locks: 5, unit: 1, fee: _levy, book: _book, prove: _prove);
    expect(w.c.waitingTxs.length, 1, reason: 'control');
    expect(_figures(w.c), beingSent, reason: 'a record moving from being sent to waiting moves no figure');
    w.node.onSubmit = () => beingSent = _figures(w.c);
    await w.c.send(to: qrMainPayCode(w.keys, addressIndex: 0), amount: _she, fee: _levy, book: _book, prove: _prove);
    expect(w.c.waitingTxs.length, 2);
    expect(_figures(w.c), beingSent);
    expect(made.change, greaterThan(BigInt.zero));
    // Every figure is the ledger's, which knows nothing of the records: Spendable is its sum less
    // the held notes (C-1223 P8), the rest its own figures, as with no record at all.
    final l = w.c.sync.ledger;
    final held = {for (final t in w.c.handedTxs) ...t.spent};
    expect(w.c.spendable, l.spendableLess(held));
    expect([w.c.pending, w.c.anchoring, w.c.claimable, w.c.locked], [l.pending, l.anchoring, l.claimable, l.locked]);
    for (final k in ['pending', 'anchoring', 'claimable', 'locked', 'pendingLine', 'anchoringLine', 'pendingEntries', 'claimableFigure', 'ledger.spendable', 'ledger.pending', 'ledger.anchoring', 'ledger.locked', 'ledger.claimable', 'ledger.pendingByBlock']) {
      expect(_figures(w.c)[k], none[k], reason: '$k is as with no record');
    }
    w.c.dispose();
  });

  test('(j) the note is seen spent by another transaction and the change never comes: the line goes, and the wallet counts it', () async {
    final w = owner(seed: 0x5a);
    await toTip(w.c);
    final made = await w.c.lock(locks: 5, unit: 1, fee: _levy, book: _book, prove: _prove);
    // The same note spent by another lock of the same seed (another device), with another change blind.
    final elsewhere = qrBuildLock(
      ledger: w.chain.maker,
      locks: 5,
      unit: 1,
      fee: _levy,
      book: _book,
      positions: [made.spent.single.position],
      random: QrLockRandom(changeBlind: Uint8List(32)..[0] = 0x77, filler: Uint8List(qrDeliveryCtBytes)),
    );
    w.chain.add(items: [elsewhere.wireItem(Uint8List(0))]);
    await w.c.round();
    expect(w.c.sync.ledger.notes.firstWhere((n) => n.position == made.spent.single.position).spentAt, isNotNull);
    expect(w.c.sync.ledger.notes.last.value, elsewhere.change, reason: 'control: the other lock\'s change is the wallet\'s, under another commitment');
    expect(qrHexOf(w.c.sync.ledger.notes.last.cm), isNot(qrHexOf(Uint8List.fromList((made.circuit['change_cm'] as List).cast<int>()))));
    expect(w.c.waitingTxs, isEmpty, reason: 'no line forever');
    expect(w.c.pendingChange, BigInt.zero);
    expect(w.c.waitingLost, 1);
    expect(w.c.pending, elsewhere.change, reason: 'what the chain holds');
    w.c.dispose();
  });

  group('Reserve actions (crypto/vectors/qr_wallet_lock.json)', () {
    final v = jsonDecode(File('../crypto/vectors/qr_wallet_lock.json').readAsStringSync()) as Map<String, dynamic>;
    final blocks = (v['blocks'] as List).cast<Map<String, dynamic>>();
    final stages = (v['stages'] as List).cast<Map<String, dynamic>>();
    final g = v['genesis'] as Map<String, dynamic>;
    final genesis = QrChainPoint(id: qrHexBytes(g['id']), height: g['height'] as int, bits: g['bits'] as int, timeMs: BigInt.parse(g['timeMs'] as String));
    final book = qrHexBytes(v['book']);
    final fee = BigInt.from(1000);

    test('a vote carries a coin in for its levy: its change is pending change; a stake claim spends no coin and waits with no change', () async {
      final tip = stages[1]['height'] as int;
      final handed = <Map<String, Object?>>[];
      final node = _VectorNode(blocks, tip, genesis.timeMs, handed);
      final c = QrWalletController(
        sync: QrWalletSync(
          ledger: QrWalletLedger(keys: QrWalletKeys.fromSeed(qrHexBytes(v['seed'])), codes: QrPrivateCodes.fresh(birth: 0)),
          genesis: genesis,
          hash: (h) => Uint8List.fromList(crypto.sha256.convert(h).bytes),
          nowMs: () => BigInt.parse('9000000000000'),
        ),
        nodes: () => [const QrNodeAddress('seed-a', 30604)],
        connect: (_) async => node,
        save: (_) async {},
      );
      for (var i = 0; i < 40 && c.phase != QrWalletPhase.atTip; i++) {
        await c.round();
      }
      expect(c.phase, QrWalletPhase.atTip);
      final locks = [for (final l in c.sync.ledger.locks.live) l.position];
      final vote = await c.reserve(mode: 'vote', lock: locks[0], choice: 'up', fee: fee, book: book, prove: _prove);
      final coin = vote.input!;
      final t = c.waitingTxs.single;
      expect([t.kind, t.amount, t.fee, t.change, t.mint, t.spent, t.lock], ['vote', BigInt.zero, fee, coin.value - fee, BigInt.zero, [coin.position], locks[0]]);
      expect(qrHexOf(t.notes.single), qrHexOf(Uint8List.fromList((vote.circuit['cm'] as List).cast<int>())));
      expect(qrHexOf(t.digest), qrHexOf(qrItemDigest(handed.single, book)));
      expect(c.pendingChange, coin.value - fee);
      final claim = await c.reserve(mode: 'claim', lock: locks[2], fee: fee, book: book, prove: _prove);
      expect(c.waitingTxs.length, 2, reason: 'the History row needs it');
      final s = c.waitingTxs[1];
      expect([s.kind, s.amount, s.fee, s.change, s.mint, s.spent, s.lock], ['claim', BigInt.zero, fee, BigInt.zero, claim.mint, <int>[], locks[2]]);
      expect(c.pendingChange, coin.value - fee, reason: 'a stake claim brings no change back');
      expect(c.pendingChangeCount, 1);
      expect(qrPendingChangeLineOf(c.handedTxs), 'Pending change: ${sheText(coin.value - fee)} SHE · waiting for block');
      c.dispose();
    });
  });

  group('(h) the line alone (lib/qr/qr_pending_change.dart)', () {
    QrHandedTx record(BigInt change, QrHandedState state) => QrHandedTx(
          kind: 'lock',
          amount: BigInt.zero,
          fee: _levy,
          change: change,
          mint: BigInt.zero,
          notes: [Uint8List(48)],
          digest: Uint8List(48),
          spent: const [0],
          lock: null,
          at: 1,
          state: state,
          handedAt: 1,
        );
    QrHandedTx waiting(BigInt change) => record(change, QrHandedState.waiting);
    QrHandedTx building(BigInt change) => record(change, QrHandedState.building);

    Future<void> pump(WidgetTester tester, List<QrHandedTx> list) =>
        tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) => QrPendingChangeLine(handed: list)))));

    test('the text: exact units, one or several transactions, being sent or waiting; nothing when none or nothing comes back', () {
      expect(qrPendingChangeText(BigInt.parse('14397415000000000'), waiting: 1), 'Pending change: 143974.15000000000 SHE · waiting for block');
      expect(qrPendingChangeText(BigInt.parse('14397414999999000'), waiting: 1), 'Pending change: 143974.14999999000 SHE · waiting for block');
      expect(qrPendingChangeText(BigInt.parse('14397415000000000'), building: 1), 'Pending change: 143974.15000000000 SHE · being sent');
      expect(qrPendingChangeText(BigInt.from(5) * _she, waiting: 2), 'Pending change: 5 SHE · 2 transactions waiting for block');
      expect(qrPendingChangeText(BigInt.from(5) * _she, building: 2), 'Pending change: 5 SHE · 2 transactions being sent');
      expect(qrPendingChangeText(BigInt.from(5) * _she, waiting: 1, building: 1), 'Pending change: 5 SHE · 2 transactions on their way');
      expect(qrPendingChangeText(BigInt.from(5) * _she, waiting: 2, building: 1), 'Pending change: 5 SHE · 3 transactions on their way');
      expect(qrPendingChangeText(BigInt.from(5) * _she, unanswered: 1), 'Pending change: 5 SHE · may still land');
      expect(qrPendingChangeText(BigInt.from(5) * _she, unanswered: 2), 'Pending change: 5 SHE · 2 transactions on their way');
      expect(qrPendingChangeText(BigInt.zero, waiting: 1), isNull);
      expect(qrPendingChangeText(null, building: 1), isNull, reason: 'an amount not known is no line, never 0');
      expect(qrPendingChangeText(BigInt.one), isNull);
      expect(qrPendingChangeLineOf(const []), isNull);
      expect(qrPendingChangeLineOf([waiting(BigInt.zero)]), isNull, reason: 'a transaction with no change makes no line');
      expect(qrPendingChangeLineOf([building(BigInt.zero)]), isNull);
      expect(qrPendingChangeLineOf([waiting(BigInt.zero), waiting(BigInt.from(7))]), 'Pending change: ${sheText(BigInt.from(7))} SHE · waiting for block');
      expect(qrPendingChangeLineOf([building(BigInt.from(7)), waiting(BigInt.zero)]), 'Pending change: ${sheText(BigInt.from(7))} SHE · being sent');
      expect(qrPendingChangeLineOf([building(BigInt.from(7)), waiting(BigInt.one)]), 'Pending change: ${sheText(BigInt.from(8))} SHE · 2 transactions on their way');
      final src = File('lib/qr/qr_pending_change.dart').readAsStringSync();
      for (final word in ['QUILL', 'DEX', 'testnet', 'interest', 'earn', 'yield', 'Testnet']) {
        expect(src.contains(word), isFalse, reason: word);
      }
    });

    testWidgets('the widget: its key, the exact figure with the small last digits, the muted secondary style; nothing at all when there is none', (tester) async {
      await pump(tester, [waiting(BigInt.parse('14397415000000000'))]);
      final f = find.byKey(kQrPendingChangeKey);
      expect(f, findsOneWidget);
      expect(kQrPendingChangeKey, const Key('continuum-pending-change'));
      final t = tester.widget<SheText>(f);
      expect(t.data, 'Pending change: 143974.15000000000 SHE · waiting for block');
      final context = tester.element(f);
      expect(t.style?.color, shearMutedOf(context));
      expect(t.style?.color, isNot(shearAccentOf(context)), reason: 'no colour that reads as Spendable');
      expect(t.style?.fontSize, 13);
      final rich = tester.widget<RichText>(find.descendant(of: f, matching: find.byType(RichText)));
      final spans = <TextSpan>[];
      rich.text.visitChildren((s) {
        if (s is TextSpan && s.text != null) spans.add(s);
        return true;
      });
      expect(spans.map((s) => s.text).join(), t.data);
      expect(spans.firstWhere((s) => s.text == '00').style?.fontSize, closeTo(13 * kSmallDigitsFontScale, 1e-9), reason: 'the last two decimals in the small font');
      await pump(tester, [waiting(BigInt.from(3) * _she), waiting(BigInt.from(4) * _she)]);
      expect(tester.widget<SheText>(find.byKey(kQrPendingChangeKey)).data, 'Pending change: 7 SHE · 2 transactions waiting for block');
      await pump(tester, [building(BigInt.from(3) * _she)]);
      expect(tester.widget<SheText>(find.byKey(kQrPendingChangeKey)).data, 'Pending change: 3 SHE · being sent');
      await pump(tester, [building(BigInt.from(3) * _she), waiting(BigInt.from(4) * _she)]);
      expect(tester.widget<SheText>(find.byKey(kQrPendingChangeKey)).data, 'Pending change: 7 SHE · 2 transactions on their way');
      for (final none in [<QrHandedTx>[], [waiting(BigInt.zero)]]) {
        await pump(tester, none);
        expect(find.byKey(kQrPendingChangeKey), findsNothing);
        expect(find.byType(Text), findsNothing, reason: 'nothing at all');
      }
    });
  });

  // ---------------------------------------------------------------------------------------------
  // STEP 4: through the real Continuum screen. Off until the main.dart insertion is applied
  // (kPendingChangeScreenTestOn, or SHEAR_PC_SCREEN=1).
  final screenOn = kPendingChangeScreenTestOn || Platform.environment['SHEAR_PC_SCREEN'] == '1';
  testWidgets('Continuum: after a lock the pending change line is under the figures, and after the block it is gone and the change is Pending', (tester) async {
    final session = await _session(tester);
    final net = qrDefaultNetwork(regtestGenesisTimeMs: BigInt.zero);
    final keys = QrWalletKeys.fromSeed(session.identity!.seedBytes);
    final chain = _chainWith(keys, [_big], genesis: net.genesis, book: net.book, reserve: net.reserve, levy: kQrSendLevy);
    final node = _Node(chain);
    await _pumpApp(tester, session, net, () => node);
    await _atTip(tester, 25);
    expect(tester.widget<Text>(find.byKey(const Key('qr-spendable'))).data, '${sheText(_big)} SHE');
    expect(find.byKey(kQrPendingChangeKey), findsNothing);
    // Vortex: 5 locks of the default size, one press.
    await tester.tap(_dest(3));
    await _pumpUntil(tester, () => find.byKey(const Key('reserve-lock-sets')).evaluate().isNotEmpty);
    await tester.enterText(find.byKey(const Key('reserve-lock-sets')), '5');
    await tester.pump();
    // The proof is held back, as a slow phone holds it: the lock is being sent.
    final gate = Completer<void>();
    _proveGate = gate;
    addTearDown(() => _proveGate = null);
    await tester.ensureVisible(find.byKey(const Key('reserve-lock')));
    await tester.tap(find.byKey(const Key('reserve-lock')));
    final change = _big - qrLockUnits[0] * BigInt.from(5) - kQrSendLevy;
    await tester.tap(_dest(0));
    expect(await _pumpUntil(tester, () => find.byKey(kQrPendingChangeKey).evaluate().isNotEmpty), isTrue, reason: 'the line shows while the lock is proved');
    expect(node.handed, isEmpty, reason: 'control: no node has it yet');
    expect(tester.widget<Text>(find.byKey(kQrPendingChangeKey)).data, 'Pending change: ${sheText(change)} SHE · being sent');
    expect(tester.widget<Text>(find.byKey(const Key('qr-spendable'))).data, '${sheText(BigInt.zero)} SHE', reason: 'Spendable dropped at the same moment');
    gate.complete();
    expect(await _pumpUntil(tester, () => node.handed.length == 1), isTrue, reason: 'the lock is handed in');
    expect(await _pumpUntil(tester, () => tester.widget<Text>(find.byKey(kQrPendingChangeKey)).data!.endsWith('waiting for block')), isTrue);
    expect(tester.widget<Text>(find.byKey(kQrPendingChangeKey)).data, 'Pending change: ${sheText(change)} SHE · waiting for block');
    expect(tester.widget<Text>(find.byKey(const Key('qr-spendable'))).data, '${sheText(BigInt.zero)} SHE', reason: 'Spendable stays the exact confirmed spendable');
    expect(tester.getTopLeft(find.byKey(kQrPendingChangeKey)).dy, greaterThan(tester.getTopLeft(find.byKey(const Key('qr-spendable'))).dy), reason: 'under the figure, never above it');
    expect(find.byKey(const Key('qr-pending')), findsNothing, reason: 'no Pending until the block');
    // The block with the lock comes.
    chain.add(items: [node.handed.single]);
    await _atTip(tester, 26);
    expect(find.byKey(kQrPendingChangeKey), findsNothing);
    expect(tester.widget<Text>(find.byKey(const Key('qr-pending'))).data, 'Pending  ${sheText(change)} SHE');
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: !screenOn);

  // FUX P3-5 (mutant M2): the old chain's pending change row has the key of this line
  // (kQrPendingChangeKey). On the new chain it is never drawn. The old ShearLedger given to the app
  // is funded and holds the change of its own send (a sealed note with no height: what the old row
  // counts), and it would draw that row; while nothing is handed in on the new chain, nothing with
  // the key is on the screen. Without the guard (`!v13 &&` in main.dart) the old row is drawn here.
  testWidgets('Continuum on the new chain: the old chain\'s pending change row is never drawn, even from an old ledger that holds its own change', (tester) async {
    final session = await _session(tester);
    final ident = session.identity!;
    final net = qrDefaultNetwork(regtestGenesisTimeMs: BigInt.zero);
    final keys = QrWalletKeys.fromSeed(ident.seedBytes);
    final chain = _chainWith(keys, [_big], genesis: net.genesis, book: net.book, reserve: net.reserve, levy: kQrSendLevy);
    final node = _Node(chain);
    final old = SealedBook.fund([5 * 100000000000], identity: ident);
    old.ledger.rememberNote(sealedNoteOn(old.from, old.seed, 3 * 100000000000));
    bool oldRowWouldShow() =>
        old.ledger.spendableFigureReady(ident.address, paymentCode: ident.paymentCode) &&
        old.ledger.unminedChangeNanos(ident.address, paymentCode: ident.paymentCode) > BigInt.zero;
    expect(oldRowWouldShow(), isTrue, reason: 'control: the old ledger is read and holds a change it would show');
    await _pumpApp(tester, session, net, () => node, ledger: old.ledger);
    await _atTip(tester, 25);
    expect(oldRowWouldShow(), isTrue, reason: 'control: still so at the tip of the new chain');
    expect(node.handed, isEmpty, reason: 'control: nothing is handed in on the new chain');
    expect(find.byKey(kQrPendingChangeKey), findsNothing, reason: 'no old-chain figure on the new chain, and never two widgets with one key');
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: !screenOn);

  // Owner orders of 21 Dec 2026: the Continuum home card lists what waits to be Spendable in an
  // aligned table, each coin with the ring of stars that light one by one per confirmation (the
  // ConfirmVortex of the old chain's Pending rows), and an exact countdown of the blocks until it
  // is Spendable: nine confirmations and then the next anchor (a multiple of 8 blocks), never a
  // vague "up to 7 blocks".
  // Round 2, FUX P3-8 and P3-3: while the wallet merges coins for a lock the user pressed, the
  // home card says so (Spendable went down and transactions wait for a block with nothing sent),
  // and it does not call those merges the wallet's own.
  testWidgets('Continuum home card: while the wallet merges coins for a lock, the card says what the merging is for', (tester) async {
    final session = await _session(tester);
    final net = qrDefaultNetwork(regtestGenesisTimeMs: BigInt.zero);
    final keys = QrWalletKeys.fromSeed(session.identity!.seedBytes);
    final chain = _chainWith(keys, [BigInt.two * _she, BigInt.from(60000000000), BigInt.from(60000000000)], genesis: net.genesis, book: net.book, reserve: net.reserve, levy: kQrSendLevy);
    final node = _Node(chain);
    await _pumpApp(tester, session, net, () => node);
    await _atTip(tester, 25);
    expect(find.byKey(const Key('qr-goal-merge')), findsNothing, reason: 'control: nothing is merged yet');
    // Vortex: one lock of pi SHE. Two coins cannot carry it: the wallet merges two first.
    await tester.tap(_dest(3));
    await _pumpUntil(tester, () => find.byKey(const Key('reserve-lock-sets')).evaluate().isNotEmpty);
    await tester.ensureVisible(find.byKey(const Key('reserve-lock')));
    await tester.tap(find.byKey(const Key('reserve-lock')));
    expect(await _pumpUntil(tester, () => node.handed.length == 1), isTrue, reason: 'control: one merge is handed in');
    await tester.tap(_dest(0));
    expect(await _pumpUntil(tester, () => find.byKey(const Key('qr-goal-merge')).evaluate().isNotEmpty), isTrue, reason: 'the home card says the wallet is merging');
    expect(_text(tester, const Key('qr-goal-merge')), startsWith('Merging your coins for this lock: step 1 of 1 is on its way.'));
    expect(find.byKey(const Key('qr-self-merge')), findsNothing, reason: 'a merge for the lock is not a merge of the wallet\'s own');
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: !screenOn);

  // Round 3, FUX P2-3: the merged coin is kept for the lock, so its row does not count down to
  // Spendable: at the end of that count Spendable did not grow, and the coin was in no row and no
  // figure through the drawn wait.
  testWidgets('Continuum home card: a coin merged for a lock is said to be kept for it, never to be Spendable in so many blocks', (tester) async {
    final session = await _session(tester);
    final net = qrDefaultNetwork(regtestGenesisTimeMs: BigInt.zero);
    final keys = QrWalletKeys.fromSeed(session.identity!.seedBytes);
    final two = BigInt.two * _she;
    final chain = _chainWith(keys, [two, BigInt.from(60000000000), BigInt.from(60000000000)], genesis: net.genesis, book: net.book, reserve: net.reserve, levy: kQrSendLevy);
    final node = _Node(chain);
    await _pumpApp(tester, session, net, () => node);
    await _atTip(tester, 25);
    await tester.tap(_dest(3));
    await _pumpUntil(tester, () => find.byKey(const Key('reserve-lock-sets')).evaluate().isNotEmpty);
    await tester.ensureVisible(find.byKey(const Key('reserve-lock')));
    await tester.tap(find.byKey(const Key('reserve-lock')));
    expect(await _pumpUntil(tester, () => node.handed.length == 1), isTrue, reason: 'control: one merge is handed in');
    await tester.tap(_dest(0));
    final merged = '${sheText(BigInt.from(120000000000) - kQrSendLevy)} SHE';
    chain.add(items: [node.handed.removeLast()]);
    await _atTip(tester, 26);
    expect(_text(tester, const Key('qr-pending-amount-0')), merged, reason: 'control: the row is the merged coin\'s');
    // Block 26 is held by the anchor after block 32, which a block may use from block 41.
    expect(_text(tester, const Key('qr-pending-left-0')), 'Kept for the merging · ready in 14 blocks');
    chain.empty(39);
    await _atTip(tester, 39);
    expect(_text(tester, const Key('qr-pending-left-0')), 'Kept for the merging · ready in 1 block');
    chain.empty(40);
    await _atTip(tester, 40);
    expect(tester.widget<Text>(find.byKey(const Key('qr-spendable'))).data, '${sheText(two)} SHE', reason: 'the merged coin is the lock\'s, not Spendable');
    expect(_text(tester, const Key('qr-goal-merge')), contains('$merged of merged coin is kept for it, and is not in Spendable.'));
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: !screenOn);

  // Round 3, FUX P3-8b. A guard: it passes with the code the lane read, and fails when the home
  // card no longer shows the line.
  testWidgets('Continuum home card: while the wallet merges two coins by itself, the card says why Spendable went down', (tester) async {
    final session = await _session(tester);
    final net = qrDefaultNetwork(regtestGenesisTimeMs: BigInt.zero);
    final keys = QrWalletKeys.fromSeed(session.identity!.seedBytes);
    final chain = _chainWith(keys, List.filled(12, BigInt.from(35000000000)), genesis: net.genesis, book: net.book, reserve: net.reserve, levy: kQrSendLevy);
    final node = _Node(chain);
    int? savedFirst;
    node.onSubmit = () => savedFirst = (session.qrState?['handed'] as List?)?.length;
    await _pumpApp(tester, session, net, () => node);
    await _atTip(tester, 25);
    expect(find.byKey(const Key('qr-self-merge')), findsNothing, reason: 'control: nothing is merged yet');
    // Quiet for a drawn 30 to 60 rounds of 10 s: the clock's own rounds.
    for (var i = 0; i < 80 && find.byKey(const Key('qr-self-merge')).evaluate().isEmpty; i++) {
      await tester.pump(const Duration(seconds: 10));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
      await tester.pump();
      expect(tester.takeException(), isNull);
    }
    // The card says it from the build on, when Spendable goes down. The merge is written to the wallet
    // file before the node is handed it (Owner decision, 22 Dec 2026), and that write is a real one, off
    // this isolate: it takes real time, not the clock's.
    expect(find.byKey(const Key('qr-self-merge')), findsOneWidget);
    expect(await _pumpUntil(tester, () => node.handed.isNotEmpty), isTrue, reason: 'control: the merge is handed in once the file has it');
    expect(node.handed.length, 1, reason: 'control: one merge of the wallet\'s own');
    expect(savedFirst, 1, reason: 'the state given to the wallet file had it before the node did');
    expect(find.byKey(const Key('qr-self-merge')), findsOneWidget);
    expect(_text(tester, const Key('qr-self-merge')), startsWith('The wallet is merging two of your coins into one,'));
    expect(find.byKey(const Key('qr-goal-merge')), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: !screenOn);

  // Round 3, PA-16: the quiet spell before a merge of the wallet's own is time (30 to 60 rounds of
  // 10 s). A click back into the window reads the chain, and is no such round: counted, the merge
  // came early and at the very moment the user came back.
  testWidgets('regained focus does not count towards the wallet\'s own merge', (tester) async {
    final session = await _session(tester);
    final net = qrDefaultNetwork(regtestGenesisTimeMs: BigInt.zero);
    final keys = QrWalletKeys.fromSeed(session.identity!.seedBytes);
    final chain = _chainWith(keys, List.filled(12, BigInt.from(35000000000)), genesis: net.genesis, book: net.book, reserve: net.reserve, levy: kQrSendLevy);
    final node = _Node(chain);
    await _pumpApp(tester, session, net, () => node);
    await _atTip(tester, 25);
    for (var i = 0; i < 61; i++) {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      // No time passes on the app's clock: every round here is a focus round, run to its end.
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
      await tester.pump();
    }
    expect(tester.takeException(), isNull);
    expect(node.handed, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: !screenOn);

  testWidgets('Continuum home card: coins on their way in an aligned table, each with its ring of stars and the exact blocks until Spendable', (tester) async {
    final session = await _session(tester);
    final net = qrDefaultNetwork(regtestGenesisTimeMs: BigInt.zero);
    final keys = QrWalletKeys.fromSeed(session.identity!.seedBytes);
    final fifteen = BigInt.from(15) * _she;
    final chain = _chainWith(keys, [_big, fifteen], genesis: net.genesis, book: net.book, reserve: net.reserve, levy: kQrSendLevy);
    int at(BigInt value) => chain.maker.notes.firstWhere((n) => n.value == value).position;
    // Block 26: a lock's change comes back; block 27: a send to itself makes two notes.
    final locked = qrBuildLock(ledger: chain.maker, locks: 5, unit: 0, fee: kQrSendLevy, book: net.book, positions: [at(_big)]);
    chain.add(items: [locked.wireItem(Uint8List(0))]);
    final moved = qrBuildSpend(ledger: chain.maker, to: qrMainPayCode(keys, addressIndex: 0), amount: _she, fee: kQrSendLevy, book: net.book, positions: [at(fifteen)]);
    chain.add(items: [moved.wireItem(Uint8List(0))]);
    final node = _Node(chain);
    await _pumpApp(tester, session, net, () => node);
    await _atTip(tester, 27);
    // Two rows, one a block, oldest first.
    for (final i in [0, 1]) {
      expect(find.byKey(Key('qr-pending-ring-$i')), findsOneWidget, reason: 'row $i has its ring of stars');
    }
    expect(tester.widget<ConfirmVortex>(find.byKey(const Key('qr-pending-ring-0'))).filled, 2, reason: 'block 26 at tip 27: two stars lit');
    expect(tester.widget<ConfirmVortex>(find.byKey(const Key('qr-pending-ring-1'))).filled, 1);
    // Blocks 26 and 27 are held by the anchor after block 32, which a block may use from block 41:
    // Spendable at tip 40, 13 blocks from tip 27.
    expect(_text(tester, const Key('qr-pending-left-0')), 'Spendable in 13 blocks');
    expect(_text(tester, const Key('qr-pending-left-1')), 'Spendable in 13 blocks');
    expect(_text(tester, const Key('qr-pending-amount-0')), '${sheText(locked.change)} SHE');
    expect(_text(tester, const Key('qr-pending-amount-1')), '${sheText(fifteen - kQrSendLevy)} SHE');
    // The columns line up: the rings, the amounts (right edges) and the countdowns start alike.
    double x(String key, {bool right = false}) => right ? tester.getTopRight(find.byKey(Key(key))).dx : tester.getTopLeft(find.byKey(Key(key))).dx;
    expect(x('qr-pending-ring-0'), x('qr-pending-ring-1'));
    expect(x('qr-pending-amount-0', right: true), x('qr-pending-amount-1', right: true));
    expect(x('qr-pending-left-0'), x('qr-pending-left-1'));
    expect(find.textContaining('up to 7 blocks'), findsNothing, reason: 'never a vague wait');
    // Copy and Show QR code sit side by side under the pay code, not stacked.
    final copy = find.byKey(const Key('qr-pay-code-copy')).first;
    final qr = find.byKey(const Key('qr-pay-code-qr-toggle')).first;
    expect(tester.getTopLeft(copy).dy, tester.getTopLeft(qr).dy);
    expect(tester.getTopRight(copy).dx, lessThan(tester.getTopLeft(qr).dx));
    // Tip 35: nine confirmations and more; both wait for the anchor, the ring full, 5 blocks left.
    chain.empty(35);
    await _atTip(tester, 35);
    expect(tester.widget<ConfirmVortex>(find.byKey(const Key('qr-pending-ring-1'))).filled, 9);
    expect(_text(tester, const Key('qr-pending-left-0')), 'Spendable in 5 blocks');
    expect(_text(tester, const Key('qr-anchoring')), 'Anchoring  ${sheText(locked.change + fifteen - kQrSendLevy)} SHE · Spendable in 5 blocks');
    expect(find.textContaining('up to 7 blocks'), findsNothing);
    // Tip 40: Spendable; the rows are gone.
    chain.empty(40);
    await _atTip(tester, 40);
    expect(find.byKey(const Key('qr-pending-ring-0')), findsNothing);
    expect(tester.widget<Text>(find.byKey(const Key('qr-spendable'))).data, '${sheText(locked.change + fifteen - kQrSendLevy)} SHE');
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: !screenOn);
}

/// A node serving a vector chain, as qr_vortex_panel_test.dart's.
class _VectorNode implements QrWalletSource, QrWalletSubmitter {
  _VectorNode(this.blocks, this.tip, this.start, this.handed);
  final List<Map<String, dynamic>> blocks;
  final int tip;
  final BigInt start;
  final List<Map<String, Object?>> handed;

  int _end(int from) => from + qrWalletRange - 1 < tip ? from + qrWalletRange - 1 : tip;
  @override
  Future<QrWalletStatus> hello() async => QrWalletStatus(tip, qrWalletRange, start);
  @override
  Future<List<Uint8List>> headers(int from) async => [for (var h = from; h <= _end(from); h++) qrHexBytes(blocks[h - 1]['header'])];
  @override
  Future<List<QrWalletBlock>> scan(int from) async =>
      [for (var h = from; h <= _end(from); h++) QrWalletBlock(h, qrWireDecode(qrHexBytes(blocks[h - 1]['served'])), null)];
  @override
  Future<QrSubmitAnswer> submit(Map<String, Object?> item) async {
    handed.add(item);
    return const QrSubmitAnswer(true, null);
  }

  @override
  void close([String reason = 'done']) {}
}

// The real app's harness (as test/qr_shearview_history_test.dart): a session with the seed, the
// app on the network a build joins, the stand-in node.
const _pw = 'test-pass-1';

Future<ShearSession> _session(WidgetTester tester) async {
  final dir = Directory.systemTemp.createTempSync('qr-pending-change-');
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  final session = ShearSession(store: File('${dir.path}/session.json'));
  await tester.runAsync(() async {
    await session.loadOrCreate();
    session.identity = createIdentity(Uint8List.fromList(List<int>.filled(32, 7)));
    session.qrNodes = const ['devnode.example:30604'];
    await session.setPassword(_pw);
    await session.persist();
  });
  return session;
}

Future<void> _pumpApp(WidgetTester tester, ShearSession session, QrNetwork net, QrWalletSource Function() node, {ShearLedger? ledger}) async {
  await tester.binding.setSurfaceSize(const Size(1200, 2800));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final now = net.genesis.timeMs + BigInt.from(86400000);
  await tester.pumpWidget(ShearWalletApp(
    session: session,
    ledger: ledger ?? (ShearLedger()..bindIdentity(session.identity!)),
    startUnlocked: true,
    skipPoolSync: true,
    hostAndroid: true,
    newChain: true,
    qrConnect: (_) async => node(),
    // A hash that meets any work: the stand-in node made no real work.
    qrHash: (_) => Uint8List(32)..[31] = 1,
    qrNowMs: () => now,
    qrProve: (inputs) async {
      await _proveGate?.future;
      return _prove(inputs);
    },
  ));
}

/// When set, the app's proofs wait for it.
Completer<void>? _proveGate;

/// Pump until [done], failing at the first exception a frame throws.
Future<bool> _pumpUntil(WidgetTester tester, bool Function() done, {int rounds = 400}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    final blown = tester.takeException();
    expect(blown, isNull, reason: 'a frame threw: $blown');
    if (done()) return true;
  }
  return done();
}

String _text(WidgetTester tester, Key key) {
  final f = find.byKey(key, skipOffstage: false);
  if (f.evaluate().isEmpty) return '';
  return [
    for (final w in tester.widgetList(find.descendant(of: f, matching: find.byWidgetPredicate((w) => w is Text || w is SelectableText), matchRoot: true, skipOffstage: false)))
      w is Text ? w.data ?? '' : (w as SelectableText).data ?? '',
  ].join(' | ');
}

Future<void> _atTip(WidgetTester tester, int height) async {
  final ok = await _pumpUntil(tester, () => _text(tester, const Key('qr-follow')).contains('Checked to block $height,'), rounds: 600);
  expect(ok, isTrue, reason: 'the wallet reads to block $height: ${_text(tester, const Key('qr-follow'))}');
}

Finder _dest(int i) => find.descendant(of: find.byType(NavigationBar), matching: find.byType(NavigationDestination)).at(i);
