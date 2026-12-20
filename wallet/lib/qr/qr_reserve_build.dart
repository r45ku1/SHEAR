// The Reserve as the wallet builds it (order C-1141: lock, vote, claim; crypto/qr/lock.js,
// reserve_tx.js and tx_build.js are the rule this follows byte for byte).
//
// A lock transaction: 2 inputs under one anchor (one coin with a dummy second input), 16 lock
// slots and one change note. A real slot holds exactly one unit (pi SHE or 5.17 SHE); the rest
// are dummies of value 0, so every lock transaction has the same shape.
//
// A Reserve action: one lock leaf in, one note in (a coin of the wallet, or a dummy of value 0),
// at most one lock leaf out, one note out. A withdrawal returns the lock's unit; a claim mints
// one period's locked return and puts the lock back naming the next period; a vote mints
// nothing (the note in pays its levy), carries one ballot tag and puts the lock back held
// until that ballot has closed: its unlock epoch is the epoch the vote names (C-1223 P2).
//
// Every lock commitment the wallet makes is blinded by its own rule (qr_reserve.dart
// qrLockBlind), so it finds its locks again from its seed (qr_lock_book.dart). Each result
// holds the public transaction and the prover's input file; the input file names the spend
// secret, so it is handed to the prover and kept nowhere.
import 'dart:math';
import 'dart:typed_data';

import 'qr_block.dart' show qrSameBytes, qrDigestLen;
import 'qr_keys.dart';
import 'qr_lock_book.dart';
import 'qr_note_seal.dart';
import 'qr_reserve.dart';
import 'qr_spend.dart' show qrChooseNotes, qrTxInputs;
import 'qr_suite.dart';
import 'qr_tree.dart';
import 'qr_wallet_ledger.dart';
import 'qr_wire.dart';

/// The item kinds in a block and on the wire (crypto/qr/block.js).
const int qrLockTxKind = 1;
const int qrReserveTxKind = 4;

/// The unit byte of an action that does not show its unit (a vote).
const int qrReserveUnitHidden = 255;
const List<String?> qrReserveModes = [null, 'withdraw', 'claim', 'vote'];
const List<String?> qrReserveChoices = [null, 'up', 'hold', 'down'];

List<int> _list(Uint8List b) => List<int>.of(b);
Uint8List _secure(Random rng, int n) => Uint8List.fromList(List<int>.generate(n, (_) => rng.nextInt(256)));
final BigInt _u64Max = (BigInt.one << 64) - BigInt.one;

bool _she(Uint8List asset) => qrSameBytes(asset, qrSheAsset);

/// A coin of the wallet as an input of the prover's file, with its path under `frontier`.
Map<String, Object?> _coinRow(QrWalletLedger ledger, QrOwnNote n, QrTreeFrontier frontier) => <String, Object?>{
      'sk': _list(ledger.keys.sk),
      'd': _list(n.d),
      'value': n.value.toString(),
      'asset': _list(n.asset),
      'rho': _list(n.rho),
      'r': _list(n.r),
      'index_bits': [for (var l = 0; l < qrTreeDepth; l++) ((n.position >> l) & 1) == 1],
      'siblings': [for (final s in ledger.tree.pathAt(n.position, frontier)) _list(s)],
      'dummy': false,
    };

/// The dummy input of value 0, derived from the spend secret and a real nullifier of the same
/// transaction (tx_build.js dummyInput): its row, and its nullifier.
({Map<String, Object?> row, Uint8List nf}) _dummy(Uint8List sk, Uint8List realNf) {
  Uint8List part(int j) => qrH('dummy', [sk, realNf, Uint8List.fromList([j])]);
  final dsk = part(0);
  final rho = part(2);
  return (
    row: <String, Object?>{
      'sk': _list(dsk),
      'd': _list(part(1)),
      'value': '0',
      'asset': _list(qrSheAsset),
      'rho': _list(rho),
      'r': _list(part(3).sublist(0, 32)),
      'index_bits': List<bool>.filled(qrTreeDepth, false),
      'siblings': [for (var l = 0; l < qrTreeDepth; l++) List<int>.filled(48, 0)],
      'dummy': true,
    },
    nf: qrNullifier(qrNullifierKey(dsk), rho),
  );
}

/// The random values of one lock transaction: the change note's blind, its ciphertext's seal
/// values, and the bytes of the second ciphertext (it delivers nothing: the wallet finds its
/// locks without it). A wallet draws them from the system's secure source; a test names them.
class QrLockRandom {
  QrLockRandom({required this.changeBlind, this.seal, required this.filler});
  final Uint8List changeBlind;
  final QrSealRandom? seal;
  final Uint8List filler;
}

class QrBuiltLock {
  QrBuiltLock._({required this.core, required this.cts, required this.digest, required this.circuit, required this.spent, required this.locks, required this.unit, required this.fee, required this.change});

  /// The bytes every node keeps: magic, anchor, two nullifiers, 16 lock commitments, the change
  /// commitment, levy, lock count, unit.
  final Uint8List core;
  final List<Uint8List> cts;

  /// What the proof is bound to: the core, both ciphertexts and the book.
  final Uint8List digest;

  /// The prover's input file (crypto/qr/spend_export.js lockCircuitInputs).
  final Map<String, Object?> circuit;

  /// The wallet's coins this transaction spends.
  final List<QrOwnNote> spent;
  final int locks;
  final int unit;
  final BigInt fee;
  final BigInt change;

  Map<String, Object?> wireItem(Uint8List proof) => <String, Object?>{'kind': qrLockTxKind, 'core': core, 'cts': cts, 'proof': proof};
  Uint8List item(Uint8List proof) => qrWireEncode(wireItem(proof));
}

/// Build a lock transaction: `locks` locks (1 to 16) of unit `unit` (0 is pi SHE, 1 is 5.17 SHE)
/// with levy `fee` for the network `book`; the rest of the coins comes back as change to the
/// wallet's own main code. `positions` names the coins (one or two); without it the wallet
/// picks. Refused with a QrError before anything is built: qr_lock_count, qr_lock_unit,
/// qr_lock_fee, qr_lock_no_anchor, qr_lock_note, qr_lock_unanchored, qr_lock_funds,
/// qr_lock_many_notes (it would take more than two coins).
QrBuiltLock qrBuildLock({
  required QrWalletLedger ledger,
  required int locks,
  required int unit,
  required BigInt fee,
  required Uint8List book,
  List<int>? positions,
  Set<int> exclude = const {},
  QrLockRandom? random,
}) {
  if (locks < 1 || locks > qrLockSlotCount) throw QrError('qr_lock_count');
  if (unit < 0 || unit >= qrLockUnits.length) throw QrError('qr_lock_unit');
  if (fee <= BigInt.zero || fee > _u64Max) throw QrError('qr_lock_fee');
  qrNeed48(book, 'book');
  final frontier = ledger.spendAnchor;
  if (frontier == null) throw QrError('qr_lock_no_anchor');
  final unitRho = qrLockUnits[unit];
  final locked = unitRho * BigInt.from(locks);
  final need = locked + fee;

  final List<QrOwnNote> notes;
  if (positions != null && positions.isNotEmpty) {
    if (positions.length > qrTxInputs || positions.toSet().length != positions.length) throw QrError('qr_lock_note');
    notes = [];
    for (final p in positions) {
      final hit = ledger.notes.where((n) => n.position == p && n.spentAt == null && _she(n.asset));
      if (hit.isEmpty) throw QrError('qr_lock_note');
      if (p >= frontier.size) throw QrError('qr_lock_unanchored');
      notes.add(hit.first);
    }
  } else {
    final usable = [
      for (final n in ledger.notes)
        if (n.spentAt == null && n.position < frontier.size && _she(n.asset) && !exclude.contains(n.position)) n,
    ];
    try {
      notes = qrChooseNotes(usable, need);
    } on QrError catch (e) {
      throw QrError(e.reason == 'qr_spend_many_notes' ? 'qr_lock_many_notes' : 'qr_lock_funds');
    }
  }
  final total = notes.fold(BigInt.zero, (s, n) => s + n.value);
  if (total < need) throw QrError('qr_lock_funds');
  final change = total - need;

  final keys = ledger.keys;
  final anchor = ledger.tree.rootAt(frontier);
  final inputs = <Map<String, Object?>>[for (final n in notes) _coinRow(ledger, n, frontier)];
  final nfs = <Uint8List>[for (final n in notes) n.nf];
  if (inputs.length < qrTxInputs) {
    final d = _dummy(keys.sk, nfs[0]);
    inputs.add(d.row);
    nfs.add(d.nf);
  }

  final own = keys.address(0);
  final ownKeys = qrDeliveryKeys(keys.seed, 0);
  final rng = Random.secure();
  final lockRhos = <Uint8List>[];
  final lockCms = <Uint8List>[];
  final slots = <Map<String, Object?>>[];
  for (var j = 0; j < qrLockSlotCount; j++) {
    final value = j < locks ? unitRho : BigInt.zero;
    final rho = qrLockOutputRho(nfs[0], nfs[1], j);
    final r = qrLockBlind(keys.nk, rho);
    lockRhos.add(rho);
    lockCms.add(qrLockCommit(value: value, addr: own.addr, rho: rho, r: r));
    slots.add(<String, Object?>{'addr': _list(own.addr), 'value': value.toString(), 'r': _list(r)});
  }
  final changeRho = qrLockOutputRho(nfs[0], nfs[1], qrLockChangeIndex);
  final changeR = qrNeed32(random?.changeBlind ?? _secure(rng, 32), 'r');
  final changeCm = qrNoteCommit(value: change, asset: qrSheAsset, addr: own.addr, rho: changeRho, r: changeR);
  final filler = random?.filler ?? _secure(rng, qrDeliveryCtBytes);
  final cts = [
    qrSealNote(xPublic: ownKeys.xPublic, hqcPublic: ownKeys.hqcPublic, value: change, asset: qrSheAsset, d: own.d, r: changeR, memo: null, rand: random?.seal),
    filler,
  ];
  for (final c in cts) {
    if (c.length != qrDeliveryCtBytes) throw QrError('qr_tx_ct_len');
  }

  final b = BytesBuilder()
    ..add('QLK1'.codeUnits)
    ..add(qrNeed48(anchor, 'anchor'))
    ..add(qrNeed48(nfs[0], 'nf0'))
    ..add(qrNeed48(nfs[1], 'nf1'));
  for (final c in lockCms) {
    b.add(c);
  }
  b
    ..add(changeCm)
    ..add(qrU64le(fee, 'fee'))
    ..add([locks, unit]);
  final core = b.toBytes();
  final digest = qrH('lockTx', [core, qrH('ct', [cts[0]]), qrH('ct', [cts[1]]), book]);

  final circuit = <String, Object?>{
    'shape': 'lock',
    'anchor': _list(anchor),
    'nfs': [for (final n in nfs) _list(n)],
    'lock_cms': [for (final c in lockCms) _list(c)],
    'change_cm': _list(changeCm),
    'lock_rhos': [for (final r in lockRhos) _list(r)],
    'change_rho': _list(changeRho),
    'fee': fee.toString(),
    'locked': locked.toString(),
    'unit': unitRho.toString(),
    'digest': _list(digest),
    'inputs': inputs,
    'slots': slots,
    'change': <String, Object?>{'addr': _list(own.addr), 'value': change.toString(), 'asset': _list(qrSheAsset), 'r': _list(changeR)},
  };
  return QrBuiltLock._(core: core, cts: cts, digest: digest, circuit: circuit, spent: notes, locks: locks, unit: unit, fee: fee, change: change);
}

/// The random values of one Reserve action: the note's blind and its ciphertext's seal values.
class QrReserveRandom {
  QrReserveRandom({required this.outBlind, this.seal});
  final Uint8List outBlind;
  final QrSealRandom? seal;
}

class QrBuiltReserve {
  QrBuiltReserve._({required this.mode, required this.core, required this.ct, required this.digest, required this.circuit, required this.lock, required this.input, required this.fee, required this.mint, required this.value, required this.num});
  final String mode;

  /// The bytes every node keeps (reserve_tx.js encodeReserveCore).
  final Uint8List core;
  final Uint8List ct;

  /// What the proof is bound to: the core, the ciphertext and the book.
  final Uint8List digest;

  /// The prover's input file (crypto/qr/spend_export.js reserveCircuitInputs).
  final Map<String, Object?> circuit;

  /// The lock leaf this action spends, and the coin it carries in (or null).
  final QrOwnLock lock;
  final QrOwnNote? input;
  final BigInt fee;

  /// What the chain mints into the note, and the note's value: the coin in and the mint, less the levy.
  final BigInt mint;
  final BigInt value;

  /// The epoch (a withdrawal, a vote) or the period (a claim) the action names.
  final int num;

  Map<String, Object?> wireItem(Uint8List proof) => <String, Object?>{'kind': qrReserveTxKind, 'core': core, 'cts': [ct], 'proof': proof};
  Uint8List item(Uint8List proof) => qrWireEncode(wireItem(proof));
}

/// Build one action of the wallet's lock at tree place `lock`: mode 'withdraw', 'claim' or
/// 'vote', with levy `fee` for the network `book`. `input`: the tree place of a coin of the
/// wallet to carry in (a vote needs one: it mints nothing and its levy must be paid). A vote
/// names its `choice` ('up', 'hold' or 'down') and, for a lock of 5.17 SHE, which of its two
/// tags it shows (`second`). The note goes to the wallet's own main code.
///
/// Refused with a QrError before anything is built: qr_reserve_mode, qr_reserve_fee,
/// qr_reserve_lock (not a live lock of this wallet), qr_reserve_choice, qr_reserve_tag (a second
/// tag for a lock of pi SHE), qr_reserve_no_anchor, qr_reserve_unanchored (no anchor holds the
/// lock's leaf yet), qr_reserve_note, qr_reserve_locked (a withdrawal before the lock's epoch
/// has ended), qr_reserve_early (a claim before the lock's period has ended),
/// qr_reserve_waiting (no vote is taken while an epoch waits), qr_reserve_funds.
QrBuiltReserve qrBuildReserve({
  required QrWalletLedger ledger,
  required String mode,
  required int lock,
  required BigInt fee,
  required Uint8List book,
  int? input,
  String? choice,
  bool second = false,
  QrReserveRandom? random,
}) {
  final modeByte = qrReserveModes.indexOf(mode);
  if (modeByte < 1) throw QrError('qr_reserve_mode');
  if (fee <= BigInt.zero || fee > _u64Max) throw QrError('qr_reserve_fee');
  qrNeed48(book, 'book');
  final book0 = ledger.locks;
  final held = book0.live.where((l) => l.position == lock);
  if (held.isEmpty) throw QrError('qr_reserve_lock');
  final k = held.first;
  final big = k.value == qrLockUnits[1];
  var choiceByte = 0;
  if (mode == 'vote') {
    choiceByte = choice == null ? -1 : qrReserveChoices.indexOf(choice);
    if (choiceByte < 1) throw QrError('qr_reserve_choice');
    if (second && !big) throw QrError('qr_reserve_tag');
  }
  final lockFrontier = book0.anchor;
  final noteFrontier = ledger.spendAnchor;
  if (lockFrontier == null || noteFrontier == null) throw QrError('qr_reserve_no_anchor');
  if (k.position >= lockFrontier.size) throw QrError('qr_reserve_unanchored');
  QrOwnNote? coin;
  if (input != null) {
    final hit = ledger.notes.where((n) => n.position == input && n.spentAt == null && _she(n.asset));
    if (hit.isEmpty) throw QrError('qr_reserve_note');
    if (input >= noteFrontier.size) throw QrError('qr_reserve_unanchored');
    coin = hit.first;
  }

  // What the action names and what the chain mints for it (ledger.js).
  final int num;
  final BigInt mint;
  var nextPeriod = k.next;
  if (mode == 'withdraw') {
    num = book0.nextEpoch;
    if (k.unlock > num) throw QrError('qr_reserve_locked');
    mint = k.value;
  } else if (mode == 'claim') {
    // The claim shows the last period that has ended in the epoch of the lock's own period,
    // not the lock's period.
    final epoch = k.next ~/ qrReservePeriods;
    final ended = book0.lastEndedPeriod(epoch);
    final bps = book0.rateBps(epoch);
    if (ended == null || ended < k.next || bps == null) throw QrError('qr_reserve_early');
    num = ended;
    mint = qrPeriodReturn(k.value, bps);
    nextPeriod = k.next + 1;
  } else {
    final counts = book0.voteEpoch;
    if (counts == null) throw QrError('qr_reserve_waiting');
    num = counts + 1;
    if (k.unlock > num) throw QrError('qr_reserve_locked');
    mint = BigInt.zero;
  }
  final inValue = coin?.value ?? BigInt.zero;
  final value = inValue + mint - fee;
  if (value.isNegative) throw QrError('qr_reserve_funds');

  final keys = ledger.keys;
  final lockNf = k.nf;
  final Map<String, Object?> noteRow;
  final Uint8List noteNf;
  if (coin != null) {
    noteRow = _coinRow(ledger, coin, noteFrontier);
    noteNf = coin.nf;
  } else {
    final d = _dummy(keys.sk, lockNf);
    noteRow = d.row;
    noteNf = d.nf;
  }
  final zero = Uint8List(qrDigestLen);
  var newLeaf = zero;
  var tag = zero;
  Uint8List? leafR;
  final lockRho = qrReserveRho(lockNf, noteNf, 0);
  if (mode != 'withdraw') {
    // The same lock under a fresh commitment, blinded by the wallet's own rule.
    leafR = qrLockBlind(keys.nk, lockRho);
    // A vote's leaf names the epoch its ballot takes effect in as the lock's unlock epoch: a
    // lock that has voted cannot be withdrawn until that ballot has closed (C-1223 P2).
    newLeaf = qrLockLeaf(qrLockCommit(value: k.value, addr: qrOwnerTag(keys.nk, k.d), rho: lockRho, r: leafR), k.id, mode == 'vote' ? num : k.unlock, nextPeriod);
  }
  if (mode == 'vote') tag = qrBallotTag(keys.sk, k.id, num, second: second);
  final unitByte = mode == 'vote' ? qrReserveUnitHidden : qrLockUnits.indexOf(k.value);

  final own = keys.address(0);
  final ownKeys = qrDeliveryKeys(keys.seed, 0);
  final outR = qrNeed32(random?.outBlind ?? _secure(Random.secure(), 32), 'r');
  final rho = qrReserveRho(lockNf, noteNf, 1);
  final cm = qrNoteCommit(value: value, asset: qrSheAsset, addr: own.addr, rho: rho, r: outR);
  final ct = qrSealNote(xPublic: ownKeys.xPublic, hqcPublic: ownKeys.hqcPublic, value: value, asset: qrSheAsset, d: own.d, r: outR, memo: null, rand: random?.seal);
  if (ct.length != qrDeliveryCtBytes) throw QrError('qr_tx_ct_len');
  final lockAnchor = book0.rootAt(lockFrontier);
  final noteAnchor = ledger.tree.rootAt(noteFrontier);

  final core = (BytesBuilder()
        ..add('QRV1'.codeUnits)
        ..add(lockAnchor)
        ..add(noteAnchor)
        ..add(lockNf)
        ..add(noteNf)
        ..add(newLeaf)
        ..add(cm)
        ..add(tag)
        ..add(qrU64le(fee, 'fee'))
        ..add(qrU64le(BigInt.from(num), 'num'))
        ..add([modeByte, unitByte, choiceByte]))
      .toBytes();
  final digest = qrH('rsvTx', [core, qrH('ct', [ct]), book]);

  final circuit = <String, Object?>{
    'shape': 'reserve-$mode',
    'lock_anchor': _list(lockAnchor),
    'note_anchor': _list(noteAnchor),
    'lock_nf': _list(lockNf),
    'note_nf': _list(noteNf),
    'cm': _list(cm),
    'rho': _list(rho),
    'fee': fee.toString(),
    'num': num.toString(),
    if (mode != 'vote') 'unit': k.value.toString(),
    'mint': mint.toString(),
    'digest': _list(digest),
    if (mode != 'withdraw') 'new_leaf': _list(newLeaf),
    if (mode != 'withdraw') 'lock_rho': _list(lockRho),
    if (mode == 'vote') 'tag': _list(tag),
    'lock': <String, Object?>{
      'sk': _list(keys.sk),
      'd': _list(k.d),
      'value': k.value.toString(),
      'rho': _list(k.rho),
      'r': _list(k.r),
      'id': _list(k.id),
      'unlock': k.unlock.toString(),
      'next': k.next.toString(),
      'index_bits': [for (var l = 0; l < qrTreeDepth; l++) ((k.position >> l) & 1) == 1],
      'siblings': [for (final s in book0.pathAt(k.position, lockFrontier)) _list(s)],
      'big': big,
      'second': mode == 'vote' && second,
    },
    'note': noteRow,
    'out': <String, Object?>{'addr': _list(own.addr), 'value': value.toString(), 'asset': _list(qrSheAsset), 'r': _list(outR)},
    if (leafR != null) 'leaf': <String, Object?>{'r': _list(leafR)},
  };
  return QrBuiltReserve._(mode: mode, core: core, ct: ct, digest: digest, circuit: circuit, lock: k, input: coin, fee: fee, mint: mint, value: value, num: num);
}
