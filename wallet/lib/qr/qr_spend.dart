// A send on the new chain, as the wallet builds it (order C-1141; docs/qr/QR-DESIGN.md sections
// 5 and 8; crypto/qr/tx.js and tx_build.js are the rule this follows byte for byte). The shape
// is uniform: 2 inputs under one anchor, 2 outputs. One coin is spent with a dummy second
// input; the first output pays the receiver and the second is the change, sealed to this
// wallet's own main code. The result holds the public transaction and the prover's input file;
// the input file names the spend secret, so it is handed to the prover and kept nowhere.
import 'dart:math';
import 'dart:typed_data';

import 'qr_keys.dart';
import 'qr_note_seal.dart';
import 'qr_pay_code.dart';
import 'qr_suite.dart';
import 'qr_tree.dart';
import 'qr_wallet_ledger.dart';
import 'qr_wire.dart';

const int qrTxInputs = 2;
const int qrTxOutputs = 2;
const int qrTxCoreBytes = 4 + 5 * 48 + 8;

/// The item kind of a plain spend in a block and on the wire (crypto/qr/block.js).
const int qrSpendKind = 0;

/// The random values of one build: each output's blind, and each ciphertext's seal values. A
/// wallet draws them from the system's secure source; a test names them.
class QrSpendRandom {
  QrSpendRandom({required this.blinds, required this.seals});
  final List<Uint8List> blinds;
  final List<QrSealRandom?> seals;
}

class QrBuiltSpend {
  QrBuiltSpend._({
    required this.anchor,
    required this.nfs,
    required this.cms,
    required this.fee,
    required this.core,
    required this.cts,
    required this.digest,
    required this.circuit,
    required this.spent,
    required this.amount,
    required this.change,
  });

  final Uint8List anchor;
  final List<Uint8List> nfs;
  final List<Uint8List> cms;
  final BigInt fee;

  /// The bytes every node keeps: magic, anchor, two nullifiers, two commitments, levy.
  final Uint8List core;
  final List<Uint8List> cts;

  /// What the proof is bound to: the core, both ciphertexts and the book.
  final Uint8List digest;

  /// The prover's input file (crypto/qr/spend_export.js). It names the spend secret.
  final Map<String, Object?> circuit;

  /// The wallet's notes this send spends.
  final List<QrOwnNote> spent;
  final BigInt amount;
  final BigInt change;

  /// The wire item a node takes, with the proof: as a value, and as its bytes.
  Map<String, Object?> wireItem(Uint8List proof) => <String, Object?>{'kind': qrSpendKind, 'core': core, 'cts': cts, 'proof': proof};
  Uint8List item(Uint8List proof) => qrWireEncode(wireItem(proof));
}

List<int> _list(Uint8List b) => List<int>.of(b);

Uint8List _secure(Random rng, int n) => Uint8List.fromList(List<int>.generate(n, (_) => rng.nextInt(256)));

bool _she(Uint8List asset) {
  final she = qrSheAsset;
  if (asset.length != she.length) return false;
  for (var i = 0; i < she.length; i++) {
    if (asset[i] != she[i]) return false;
  }
  return true;
}

/// The notes a send of `need` (amount and levy) uses, from the unspent SHE notes the anchor
/// holds: the smallest single note that covers it, else the two notes that cover it with the
/// least change. A send that would take more than two notes is not built here.
List<QrOwnNote> qrChooseNotes(List<QrOwnNote> usable, BigInt need) {
  final sorted = List<QrOwnNote>.of(usable)..sort((a, b) => a.value.compareTo(b.value));
  for (final n in sorted) {
    if (n.value >= need) return [n];
  }
  List<QrOwnNote>? best;
  BigInt? least;
  for (var i = 0; i < sorted.length; i++) {
    for (var j = i + 1; j < sorted.length; j++) {
      final sum = sorted[i].value + sorted[j].value;
      if (sum < need) continue;
      if (least == null || sum < least) {
        least = sum;
        best = [sorted[i], sorted[j]];
      }
      break;
    }
  }
  if (best != null) return best;
  final all = sorted.fold(BigInt.zero, (s, n) => s + n.value);
  throw QrError(all >= need ? 'qr_spend_many_notes' : 'qr_spend_funds');
}

// Part `j` of the second input of a send of one coin: derived from the spend secret and that coin's nullifier.
Uint8List _dummyPart(Uint8List sk, Uint8List nf0, int j) => qrH('dummy', [sk, nf0, Uint8List.fromList([j])]);

/// The nullifier of that second input.
Uint8List qrDummyNullifier(Uint8List sk, Uint8List nf0) => qrNullifier(qrNullifierKey(_dummyPart(sk, nf0, 0)), _dummyPart(sk, nf0, 2));

/// Build a send of `amount` to `to` with levy `fee` for the network `book`. `positions` names
/// the notes to spend (one or two); without it the wallet picks ([qrChooseNotes]). Refused with
/// a QrError before anything is built: qr_spend_amount, qr_spend_fee, qr_spend_no_anchor (the
/// wallet holds no anchor the next block may use), qr_spend_note (not an unspent SHE note of
/// this wallet), qr_spend_unanchored (the anchor does not hold it yet), qr_spend_funds,
/// qr_spend_many_notes, qr_spend_note_held (a note named in `positions` is in `exclude`).
/// `exclude`: positions of notes the wallet must not spend (those of sends already on their way),
/// whether it picks the notes or they are named.
QrBuiltSpend qrBuildSpend({
  required QrWalletLedger ledger,
  required QrPayCode to,
  required BigInt amount,
  required BigInt fee,
  required Uint8List book,
  List<int>? positions,
  Set<int> exclude = const {},
  Uint8List? memo,
  QrSpendRandom? random,
}) {
  final u64 = (BigInt.one << 64) - BigInt.one;
  if (amount <= BigInt.zero || amount > u64) throw QrError('qr_spend_amount');
  if (fee <= BigInt.zero || fee > u64) throw QrError('qr_spend_fee');
  qrNeed48(book, 'book');
  final frontier = ledger.spendAnchor;
  if (frontier == null) throw QrError('qr_spend_no_anchor');
  final need = amount + fee;

  final List<QrOwnNote> notes;
  if (positions != null && positions.isNotEmpty) {
    if (positions.length > qrTxInputs || positions.toSet().length != positions.length) throw QrError('qr_spend_note');
    notes = [];
    for (final p in positions) {
      // A coin a transaction on its way holds is not spent twice (C-1223 P8), named or not.
      if (exclude.contains(p)) throw QrError('qr_spend_note_held');
      final hit = ledger.notes.where((n) => n.position == p && n.spentAt == null && _she(n.asset));
      if (hit.isEmpty) throw QrError('qr_spend_note');
      if (p >= frontier.size) throw QrError('qr_spend_unanchored');
      notes.add(hit.first);
    }
  } else {
    final usable = [
      for (final n in ledger.notes)
        if (n.spentAt == null && n.position < frontier.size && _she(n.asset) && !exclude.contains(n.position)) n,
    ];
    notes = qrChooseNotes(usable, need);
  }
  final total = notes.fold(BigInt.zero, (s, n) => s + n.value);
  if (total < need) throw QrError('qr_spend_funds');
  final change = total - need;

  final keys = ledger.keys;
  final anchor = ledger.tree.rootAt(frontier);
  final inputs = <Map<String, Object?>>[];
  final nfs = <Uint8List>[];
  for (final n in notes) {
    final path = ledger.tree.pathAt(n.position, frontier);
    inputs.add(<String, Object?>{
      'sk': _list(keys.sk),
      'd': _list(n.d),
      'value': n.value.toString(),
      'asset': _list(n.asset),
      'rho': _list(n.rho),
      'r': _list(n.r),
      'index_bits': [for (var l = 0; l < qrTreeDepth; l++) ((n.position >> l) & 1) == 1],
      'siblings': [for (final s in path) _list(s)],
      'dummy': false,
    });
    nfs.add(n.nf);
  }
  if (inputs.length < qrTxInputs) {
    // The dummy second input: derived from the spend secret and the real nullifier, value 0.
    Uint8List part(int j) => _dummyPart(keys.sk, nfs[0], j);
    final sk = part(0);
    final rho = part(2);
    inputs.add(<String, Object?>{
      'sk': _list(sk),
      'd': _list(part(1)),
      'value': '0',
      'asset': _list(qrSheAsset),
      'rho': _list(rho),
      'r': _list(part(3).sublist(0, 32)),
      'index_bits': List<bool>.filled(qrTreeDepth, false),
      'siblings': [for (var l = 0; l < qrTreeDepth; l++) List<int>.filled(48, 0)],
      'dummy': true,
    });
    nfs.add(qrNullifier(qrNullifierKey(sk), rho));
  }

  final rng = Random.secure();
  if (random != null && (random.blinds.length != qrTxOutputs || random.seals.length != qrTxOutputs)) throw QrError('qr_spend_random');
  final own = keys.address(0);
  final ownKeys = qrDeliveryKeys(keys.seed, 0);
  final outs = [
    (addr: to.addr, d: to.d, x: to.xPublic, hqc: to.hqcPublic, value: amount, memo: memo),
    (addr: own.addr, d: own.d, x: ownKeys.xPublic, hqc: ownKeys.hqcPublic, value: change, memo: null),
  ];
  final cms = <Uint8List>[];
  final cts = <Uint8List>[];
  final outputs = <Map<String, Object?>>[];
  final rhos = <Uint8List>[];
  for (var i = 0; i < qrTxOutputs; i++) {
    final o = outs[i];
    final r = qrNeed32(random?.blinds[i] ?? _secure(rng, 32), 'r');
    final rho = qrOutputRho(nfs[0], nfs[1], i);
    rhos.add(rho);
    cms.add(qrNoteCommit(value: o.value, asset: qrSheAsset, addr: o.addr, rho: rho, r: r));
    cts.add(qrSealNote(xPublic: o.x, hqcPublic: o.hqc, value: o.value, asset: qrSheAsset, d: o.d, r: r, memo: o.memo, rand: random?.seals[i]));
    outputs.add(<String, Object?>{'addr': _list(o.addr), 'value': o.value.toString(), 'asset': _list(qrSheAsset), 'r': _list(r)});
  }

  final core = (BytesBuilder()
        ..add('QTX1'.codeUnits)
        ..add(qrNeed48(anchor, 'anchor'))
        ..add(qrNeed48(nfs[0], 'nf0'))
        ..add(qrNeed48(nfs[1], 'nf1'))
        ..add(qrNeed48(cms[0], 'cm0'))
        ..add(qrNeed48(cms[1], 'cm1'))
        ..add(qrU64le(fee, 'fee')))
      .toBytes();
  if (core.length != qrTxCoreBytes) throw QrError('qr_tx_core_len');
  for (final c in cts) {
    if (c.length != qrDeliveryCtBytes) throw QrError('qr_tx_ct_len');
  }
  final digest = qrH('tx', [core, qrH('ct', [cts[0]]), qrH('ct', [cts[1]]), book]);

  final circuit = <String, Object?>{
    'anchor': _list(anchor),
    'nfs': [for (final n in nfs) _list(n)],
    'cms': [for (final c in cms) _list(c)],
    'rhos': [for (final r in rhos) _list(r)],
    'fee': fee.toString(),
    'digest': _list(digest),
    'inputs': inputs,
    'outputs': outputs,
  };
  return QrBuiltSpend._(
    anchor: anchor,
    nfs: nfs,
    cms: cms,
    fee: fee,
    core: core,
    cts: cts,
    digest: digest,
    circuit: circuit,
    spent: notes,
    amount: amount,
    change: change,
  );
}
