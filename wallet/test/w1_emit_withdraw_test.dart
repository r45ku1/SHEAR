// W1 (node F2 at 99d2): node/tests/test_dart_withdraw_queue_v12.js mines a
// lock, a vote and a claim, then hands bin/emit_matured_withdraw.dart one
// fixture (withdrawFixture + heightsOf) and expects one posted withdraw. It
// got "no post 0 remark=": nothing posted and no reason. These cases build
// that fixture's shape here (the same keys, the same host, leaf and tranche
// rows) and run the tool's own body on it.
//
// (b) The tool remembered its host (the lock's change note) with no dest,
// which no wallet does: the lock keeps its change on the wallet's own dest
// (ShearLedger._sendSealedLock). The Spendable pool (X2: the withdraw host is
// a pool note) takes no note without a dest, so the host was never picked.
// (a) Every withdraw that posts nothing names its reason.
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_admit.dart';
import 'package:shear_wallet/shear_eip712.dart';
import 'package:shear_wallet/shear_fs1.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_note.dart';
import 'package:shear_wallet/shear_reserve.dart';
import 'package:shear_wallet/shear_ristretto.dart';
import 'package:shear_wallet/shear_withdraw.dart';

import '../bin/emit_matured_withdraw.dart' as emit;
import 'support/spend_chain.dart';

String _hex(List<int> raw) => raw.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

const _t0 = 1700000000000;

// The reasons a withdraw that posts nothing names (display texts, pinned here).
const _noteSetMissing = "The node's note set does not hold this note yet. Try again once the node has synced.";
const _unbuilt = 'The withdraw could not be built. Nothing was posted.';
const _noLock = 'No Reserve lock to withdraw.';
const _noNode = 'No node took this: nothing was posted or recorded.';

/// The node test's withdraw fixture: the wallet's seed and dest, the note
/// set it proves against (pub || commit rows) and its anchor, the host (the
/// lock's change: kind send, its own spend seed, no dest), [leaves] matured
/// pi leaves of the seed's first portal with their tranche rows (epoch
/// [trancheEpoch]), the epoch clock at the portal's withdraw slot, the tip,
/// the host's mined height and header 1. [hostInSet] false: the node's note
/// set does not hold the host.
Map<String, Object?> _fixture({bool hostInSet = true, int trancheEpoch = 0, int leaves = 1, bool waitFirst = false, String? magic}) {
  final who = createIdentity();
  final seed = hexToBytes(who.seedHex);
  final two = portalsFromSeed(seed, 2);
  final reserve0 = ShearReserve()
    ..currentEpoch = 1
    ..epochStartMs = _t0;
  // U5: with [waitFirst], a second portal (one matured leaf) whose withdraw
  // slot is still ahead comes first; the run's own portal is the one whose
  // slot has passed.
  final ids = [for (final p in two) p['portalId'] as String];
  final slots = [for (final id in ids) vaultWithdrawSlotMs(reserve0, 0, id)];
  final early = slots[0] <= slots[1] ? 0 : 1;
  final portal = waitFirst ? ids[early] : ids[0];
  final portalIndex = waitFirst ? early : 0;
  final waiting = ids[1 - early];
  final hostSeed = randomBytes(32);
  final host = attachAdmitPub(
    sealCoinbaseNote(4000, dest20: Uint8List(20)..[0] = 3, kind: 'send'),
    spendSeed: hostSeed,
  );
  final other = attachAdmitPub(sealCoinbaseNote(5000, dest20: Uint8List(20)..[0] = 4, kind: 'send'),
      spendSeed: randomBytes(32));
  final inSet = hostInSet ? host : other;
  final leafRows = <Map<String, Object?>>[];
  final tranches = <Map<String, Object?>>[];
  if (waitFirst) {
    final scalar = scalarBytes(randomScalar());
    final blind = scalarBytes(randomScalar());
    final note = vaultLeafNote(amount: kPiSheNanos, scalar: scalar, blind: blind, unlock: 0);
    leafRows.add({
      'scalar': _hex(scalar),
      'blind': _hex(blind),
      'note': _hex(note),
      'unlock': 0,
      'amount': kPiSheNanos,
      'epochs': [trancheEpoch],
      'withdrawPeriod': 0,
      'portalId': waiting,
      'lockIndex': 1 - early,
    });
    tranches.add({'commit': _hex(note.sublist(32, 64)), 'epoch': trancheEpoch, 'remainMs': 0, 'portalId': waiting});
  }
  for (var i = 0; i < leaves; i++) {
    final scalar = scalarBytes(randomScalar());
    final blind = scalarBytes(randomScalar());
    final note = vaultLeafNote(amount: kPiSheNanos, scalar: scalar, blind: blind, unlock: 0);
    leafRows.add({
      'scalar': _hex(scalar),
      'blind': _hex(blind),
      'note': _hex(note),
      'unlock': 0,
      'amount': kPiSheNanos,
      'epochs': [trancheEpoch],
      'withdrawPeriod': 0,
      'portalId': portal,
      'lockIndex': portalIndex,
    });
    tranches.add({'commit': _hex(note.sublist(32, 64)), 'epoch': trancheEpoch, 'remainMs': 0, 'portalId': portal});
  }
  final reserve = ShearReserve()
    ..currentEpoch = 1
    ..epochStartMs = _t0;
  return {
    'seed': who.seedHex,
    'dest': who.address,
    'nonce': _hex(Uint8List(32)
      ..[0] = 9
      ..[31] = 7),
    'nowMs': vaultWithdrawSlotMs(reserve, 0, portal),
    'epochStartMs': _t0,
    'currentEpoch': 1,
    'anchor': 32,
    'notes': _hex([...(inSet['admitPub'] as Uint8List), ...(inSet['commit'] as Uint8List)]),
    'host': {
      'kind': 'send',
      'commit': _hex(host['commit'] as Uint8List),
      'noteCommit': _hex(host['noteCommit'] as Uint8List),
      'r': _hex(host['r'] as Uint8List),
      'admitPub': _hex(host['admitPub'] as Uint8List),
      'nanos': 4000,
      'spendSeed': _hex(hostSeed),
    },
    'leaves': leafRows,
    'tranches': tranches,
    'tip': 40,
    'heights': {_hex(host['commit'] as Uint8List): 1},
    'genesisHeader': testGenesisHeaderHex(),
    // The book the fixture's node is on (bin/emit_heights.dart applies it).
    if (magic != null) 'magic': magic,
  };
}

/// Whether the posted withdraw's principal opening verifies when the tx
/// digest is taken under [book]: the check the node makes with its own book
/// (crypto/reserve_vault.js: the opening is a Schnorr proof over
/// "shear-withdraw-principal-v1" || txDigestV3(tx, magic) || portalId). The
/// retire proof and the owner signature are bound to the same digest.
bool _principalOpensUnder(Map<String, Object?> posted, Map leaf, String book) {
  final body = Map<String, Object?>.from(posted)
    ..remove('retireProof')
    ..remove('principalProof');
  final digest = withdrawTxDigest(tx: body, magic: book);
  final proof = posted['principalProof'] as Map;
  final note = hexToBytes(leaf['note'] as String);
  final amount = leaf['amount'] as int;
  expect(leaf['unlock'], 0, reason: 'the fixture leaf has no unlock term');
  final p = subBytes(
    Uint8List.fromList(note.sublist(32, 64)),
    mulGBytes(scalarBytes(scalarFromU64(BigInt.from(amount)))),
  );
  final extra = Uint8List.fromList([
    ...utf8.encode('shear-withdraw-principal-v1'),
    ...digest,
    ...hexToBytes(leaf['portalId'] as String),
  ]);
  return schnorrVerifyH(
    pointFrom(p),
    {'R': hexToBytes(proof['R'] as String), 'z': hexToBytes(proof['z'] as String)},
    extra,
  );
}

/// The tool's run: its JSON, or the reason it gives for posting nothing.
Future<({Map<String, Object?>? out, String? refused})> _run(Map<String, Object?> raw) async {
  try {
    return (out: await emit.emitMaturedWithdraw(raw), refused: null);
  } on StateError catch (e) {
    return (out: null, refused: e.message);
  }
}

void main() {
  setUpAll(() {
    expect(Fs1Native.tryLoad(), isNotNull, reason: 'fs1_prover_unavailable');
  });

  test('W1: the emit tool on the node fixture shape posts one matured withdraw', () async {
    final run = await _run(_fixture());
    expect(run.refused, isNull, reason: 'the tool posted nothing: ${run.refused}');
    final posted = run.out!['posted'] as Map;
    expect(posted['kind'], 'withdraw');
    expect(run.out!['receipt'], isNotNull, reason: 'the payout receipt opening');
    expect(run.out!['changeNote'], isNotNull, reason: 'the host change opening');
  }, timeout: const Timeout(Duration(minutes: 5)));

  // r46f WH46f-1: buildProvedWithdraw took the compiled book
  // (`String magic = kBookMagic`) and its caller named none, so on a regtest
  // ledger the FS-1 spend was proved for shear-regtest while the tx digest,
  // the retire proof, the principal opening and the owner signature named
  // shear-testnet-v12: a node on regtest refuses that withdraw (stake_reward).
  // Red before the fix, by assertion: the opening verifies under the compiled
  // book and not under the ledger's.
  test('WH46f-1: a withdraw built on the regtest book binds the regtest book', () async {
    final raw = _fixture(magic: kRegtestBookMagic);
    final run = await _run(raw);
    expect(run.refused, isNull, reason: 'the tool posted nothing: ${run.refused}');
    final posted = Map<String, Object?>.from(run.out!['posted'] as Map);
    expect(posted['kind'], 'withdraw');
    final leaf = (raw['leaves'] as List).single as Map;
    expect(_principalOpensUnder(posted, leaf, kRegtestBookMagic), isTrue,
        reason: 'the withdraw names the book its ledger is on');
    expect(_principalOpensUnder(posted, leaf, kBookMagic), isFalse,
        reason: 'and not the compiled book');
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('WH46f-1: a withdraw built on the testnet book binds the testnet book (control)', () async {
    final raw = _fixture();
    final run = await _run(raw);
    expect(run.refused, isNull, reason: 'the tool posted nothing: ${run.refused}');
    final posted = Map<String, Object?>.from(run.out!['posted'] as Map);
    final leaf = (raw['leaves'] as List).single as Map;
    expect(_principalOpensUnder(posted, leaf, kBookMagic), isTrue);
    expect(_principalOpensUnder(posted, leaf, kRegtestBookMagic), isFalse);
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('W1: a withdraw whose host the node note set does not hold posts nothing and names that', () async {
    final run = await _run(_fixture(hostInSet: false));
    expect(run.out, isNull);
    expect(run.refused, startsWith('no post 0 remark=$_noteSetMissing '), reason: '${run.refused}');
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('W1: a withdraw whose leaves have not matured posts nothing and names the open epoch', () async {
    final run = await _run(_fixture(trancheEpoch: 1));
    expect(run.out, isNull);
    expect(run.refused, startsWith('no post 0 remark=${reserveEpochStillOpenCopy()} '), reason: '${run.refused}');
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('W1: a withdraw the wallet cannot build (more leaves than one withdraw signs) posts nothing and says so',
      () async {
    final run = await _run(_fixture(leaves: 17));
    expect(run.out, isNull);
    expect(run.refused, startsWith('no post 0 remark=$_unbuilt '), reason: '${run.refused}');
  }, timeout: const Timeout(Duration(minutes: 5)));

  // The two refusals before any read: no node to post to, and no lock leaf
  // to withdraw. A stale notice from an earlier post never stands in.
  // U5 (VS r7 P3-2, CA P3-3): one portal's wait never stands in for another
  // portal's own refusal. Portal A's slot is still ahead (a wait); portal B's
  // has passed but it has more leaves than one withdraw signs. The run names
  // B's reason, not A's slot.
  test('U5: a portal that cannot be built after another portal waits for its slot names its own reason', () async {
    final run = await _run(_fixture(leaves: 17, waitFirst: true));
    expect(run.out, isNull);
    expect(run.refused, startsWith('no post 0 remark=$_unbuilt '), reason: '${run.refused}');
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('W1: a withdraw with no node, or with no lock leaf, posts nothing and names why', () async {
    final id = createIdentity();
    final seed = hexToBytes(id.seedHex);
    final noNode = ShearLedger()..bindIdentity(id);
    noNode.noteReserveRemark('an earlier notice');
    final reserve = ShearReserve()
      ..currentEpoch = 1
      ..epochStartMs = _t0;
    final none = await postMaturedWithdraws(noNode,
        reserve: reserve, dest: id.address, payout: id.address, nowMs: _t0 * 2, spendSeed: seed);
    expect(none, isEmpty);
    expect(noNode.reserveRemark, _noNode);
    final noLeaf = ShearLedger()..bindIdentity(id);
    noLeaf.noteReserveRemark('an earlier notice');
    final empty = await postMaturedWithdraws(noLeaf,
        reserve: reserve,
        dest: id.address,
        payout: id.address,
        nowMs: _t0 * 2,
        spendSeed: seed,
        leaves: const <Map<String, Object?>>[]);
    expect(empty, isEmpty);
    expect(noLeaf.reserveRemark, _noLock);
  });
}
