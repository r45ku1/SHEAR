// combined-1120 pending: a merge output is this wallet's own coin on its way to
// Spendable. It is counted once (the Pending line, then Unconfirmed once mined),
// never also as an incoming receipt, and never becomes a block-reward row.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_fs1.dart' show fs1ReadyHeight, kFs1AnchorQuantum;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';

import 'support/sealed_book.dart';
import 'support/scanned_book.dart';

const _pw = 'own-merge-pass-1';
const _nanos = 200000000;
const _count = 10;

class _Pool extends SealedNotePool {
  final List<Map<String, dynamic>> sends = [];
  List<String> chainTags = const [];

  @override
  Future<Map<String, dynamic>> fluxset({String? since}) async => servedFluxset(spendTags: chainTags);

  @override
  Future<Map<String, dynamic>> send({
    required String from,
    required String to,
    Map<String, dynamic>? memoCt,
    String? open,
    String? sig,
    String? portalOpen,
    String? kind,
    String? programId,
    String? choice,
    int? currentEpoch,
    int? epochStartMs,
    String? change,
    String? spendPub,
    String? ephPub,
    List<dynamic>? vin,
    List<dynamic>? vout,
    dynamic excess,
    Map<String, dynamic>? admitProof,
    List<Map<String, dynamic>>? admitProofs,
    String? spendTag,
    int? fee,
    int paintedOwedNanos = 0,
    bool legacyPoolSend = false,
    bool publicConsent = false,
    required String nanosWire,
    String? id,
    String? withdrawNonce,
    String? portalId,
    String? payoutPortalId,
    String? lockAuth,
    String? ownerPub,
    String? vaultLockNote,
    String? fs1,
    int? anchor,
  }) async {
    final body = walletSendBody(
      from: from, to: to, memoCt: memoCt, open: open, sig: sig, portalOpen: portalOpen, kind: kind,
      programId: programId, choice: choice, currentEpoch: currentEpoch, epochStartMs: epochStartMs, change: change,
      spendPub: spendPub, ephPub: ephPub, vin: vin, vout: vout, excess: excess, admitProof: admitProof,
      admitProofs: admitProofs, spendTag: spendTag, fee: fee, paintedOwedNanos: paintedOwedNanos, nanosWire: nanosWire,
      id: id, withdrawNonce: withdrawNonce, portalId: portalId, payoutPortalId: payoutPortalId, fs1: fs1, anchor: anchor,
      lockAuth: lockAuth, ownerPub: ownerPub, vaultLockNote: vaultLockNote,
    );
    lastSendBase = baseUrl;
    lastSendWalkThrew = false;
    sends.add(body);
    return {'ok': true, 'tx': {'id': 'tx-${sends.length}', 'from': from, 'to': to, 'nanos': nanosWire, 'kind': kind ?? 'send'}};
  }
}

typedef _Wallet = ({ShearLedger ledger, _Pool pool});

class _Fixture {
  _Fixture() : id = createIdentity() {
    seed = seedOf(id);
    final probe = ShearLedger()..bindIdentity(id);
    dest = probe.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
    dests = probe.exportedDests();
    stealth = probe.exportStealthDests();
    final top = (_count ~/ kFs1AnchorQuantum) * kFs1AnchorQuantum;
    for (var i = 0; i < _count; i++) {
      final at = 1 + i <= top ? 1 + i : top;
      notes.add(sealedNoteOn(dest, seed, _nanos, height: at)..['bodyProven'] = true);
    }
  }

  final ShearIdentity id;
  late final Uint8List seed;
  late final String dest;
  late final List<String> dests;
  late final Map<String, String> stealth;
  final List<Map<String, dynamic>> notes = [];
  int get tip => _count + ShearLedger.spendableConfirmations;

  _Wallet load(Object rows, {Object? merges, List<Map<String, dynamic>>? txs, bool settle = true, List<String>? ds, Map<String, String>? st}) {
    final dests = ds ?? this.dests;
    final stealth = st ?? this.stealth;
    final pool = _Pool();
    final ledger = ShearLedger(pool: pool)..bindIdentity(id);
    pool.follow = ledger;
    ledger.spendSeed = seed;
    ledger.autoConsolidate = false;
    ledger.restoreDests(dests);
    ledger.restoreStealthDests(stealth);
    if (txs != null && txs.isNotEmpty) {
      applyUserArchive(ledger, {'dests': dests, 'stealth': stealth, 'sealedHeight': tip, 'txs': txs});
    }
    for (final n in notes) {
      pool.addLive(n, n['height'] as int);
    }
    ledger.restoreSessionNotes(rows, paymentCode: id.paymentCode);
    if (merges != null) ledger.restoreSessionMerges(merges);
    ledger.pinTestBook();
    if (settle) {
      ledger.noteLiveHeight(tip);
      ledger.settleTo(tip);
      ledger.scanToTip();
      ledger.recheckRestFrameSpendableNanos(id.address, paymentCode: id.paymentCode);
    }
    return (ledger: ledger, pool: pool);
  }

  List<Map<String, dynamic>> get fullRows => [for (final n in notes) _row(n) as Map<String, dynamic>];

  int spendable(ShearLedger l) {
    l.recheckRestFrameSpendableNanos(id.address, paymentCode: id.paymentCode);
    return l.spendableOwnedNanos(id.address, paymentCode: id.paymentCode).toInt();
  }

  int pending(ShearLedger l) => l.pendingNanos(id.address, paymentCode: id.paymentCode).toInt();
  int sendable(ShearLedger l) => l.plannerSelectableNanos(id.address, paymentCode: id.paymentCode).toInt();

  Future<int> merge(_Wallet w) => w.ledger.consolidateSpendableNotes(
      restFrame: id.address, paymentCode: id.paymentCode, spendSeed: seed, allowPublicHttp: true, publicNode: false);
}

Object? _row(Object? v) {
  if (v is Uint8List) return <String, String>{'__b64': base64Encode(v)};
  if (v is Map) return <String, dynamic>{for (final e in v.entries) e.key.toString(): _row(e.value)};
  if (v is List) return [for (final x in v) _row(x)];
  return v;
}


int _painted(_Fixture f, ShearLedger l) =>
    l.unminedChangeNanos(f.id.address, paymentCode: f.id.paymentCode).toInt();
int _unconfirmed(_Fixture f, ShearLedger l) =>
    l.unconfirmedIncomingNanos(f.id.address, paymentCode: f.id.paymentCode).toInt();

/// Block-reward rows (blockfound, coinbase, pot...) in the history and in
/// the archive a save and a shewall export write.
List<String> _rewardRows(ShearLedger l) => [
      for (final t in l.transactions)
        if (isWalletBlockKind(t.kind)) '${t.kind}:${t.units}:${t.id}',
      for (final t in (ledgerUserArchive(l)['txs'] as List? ?? const []))
        if (t is Map && isWalletBlockKind((t['kind'] ?? '').toString())) 'archive:${t['kind']}:${t['units']}',
    ];

void main() {
  late Directory dir;
  late String path;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('shear-own-merge-');
    path = '${dir.path}/session.json';
  });
  tearDown(() => dir.deleteSync(recursive: true));

  test('ledger Pending counts a merge in flight once, after the Pending line has replayed the notes', () async {
    final f = _Fixture();
    final w = f.load(f.fullRows);
    expect(await f.merge(w), 1);
    final out = _count * _nanos - 2 * _nanos - (w.pool.sends.single['fee'] as num).toInt();
    expect(f.pending(w.ledger), out, reason: 'before any replay');
    expect(_painted(f, w.ledger), out, reason: 'the Pending line (it replays the notes)');
    expect(f.pending(w.ledger), out, reason: 'after the replay: the merge output is not also an incoming receipt');
    expect(_unconfirmed(f, w.ledger), 0);
    expect(_rewardRows(w.ledger), isEmpty);
  });

  test(
      'a merge in flight: Spendable, Pending and Unconfirmed of a wallet never reloaded equal a wallet reloaded from '
      'its posting save, at every block through mined, reorg, mined again and maturity; no block-reward row', () async {
    final f = _Fixture();
    final stay = f.load(f.fullRows);
    final first = f.load(f.fullRows);
    expect(await f.merge(stay), 1);
    expect(await f.merge(first), 1);
    // The save the app makes before the body leaves (merge hook -> whole ledger),
    // taken before any Pending read replays the notes.
    final s = ShearSession(store: File(path));
    await s.loadOrCreate();
    s.identity = f.id;
    await s.setPassword(_pw);
    s
      ..rememberedDests = first.ledger.exportedDests()
      ..rememberedStealth = first.ledger.exportStealthDests()
      ..rememberedNotes = first.ledger.exportNotesForSession()
      ..rememberedMerges = first.ledger.exportMergesForSession()
      ..rememberedTxs = [for (final t in first.ledger.transactions) if (t.kind != 'sample') t.toJson()];
    await s.persist();
    final u = ShearSession(store: File(path));
    await u.loadOrCreate();
    await u.unlock(_pw);
    final back = f.load(u.rememberedNotes,
        merges: u.rememberedMerges, txs: u.rememberedTxs, ds: u.rememberedDests, st: u.rememberedStealth);
    back.pool.sends.addAll(first.pool.sends);

    final fee = (stay.pool.sends.single['fee'] as num).toInt();
    final whole = _count * _nanos - fee;
    var blocks = 0;
    void same(String at, {required bool settled}) {
      blocks++;
      for (final (name, w) in [('never reloaded', stay), ('reloaded', back)]) {
        final sp = f.spendable(w.ledger);
        final pe = _painted(f, w.ledger);
        final un = _unconfirmed(f, w.ledger);
        expect(sp + pe + un, whole, reason: '$name: Spendable + Pending + Unconfirmed is the whole less the fee, $at');
        expect(f.pending(w.ledger), pe + un, reason: '$name: ledger Pending is the two lines, $at');
        expect(f.sendable(w.ledger), sp, reason: '$name: Spendable is what a send can use, $at');
        expect(_rewardRows(w.ledger), isEmpty, reason: '$name: an own merge output is no block reward, $at');
        if (settled) expect(sp, whole, reason: '$name: settled, $at');
      }
      expect(f.spendable(back.ledger), f.spendable(stay.ledger), reason: 'Spendable, $at');
      expect(_painted(f, back.ledger), _painted(f, stay.ledger), reason: 'Pending line, $at');
      expect(_unconfirmed(f, back.ledger), _unconfirmed(f, stay.ledger), reason: 'Unconfirmed line, $at');
    }

    same('posted', settled: false);
    final chains = <ShearLedger, BodyChain>{};
    for (final w in [stay, back]) {
      final chain = BodyChain(tip: w.ledger.bookTip);
      w.pool.bodyChain = chain;
      chains[w.ledger] = chain;
    }
    Future<void> mineAt(int h) async {
      for (final w in [stay, back]) {
        chains[w.ledger]!.mineSpend(h, w.pool.sends.single);
        w.pool.chainTags = (w.ledger.pendingMerges.single['inputTags'] as List).cast<String>();
        await w.ledger.syncCreditsNanos(f.id.address, paymentCode: f.id.paymentCode);
      }
    }

    Future<void> extendTo(int h) async {
      for (final w in [stay, back]) {
        chains[w.ledger]!.extendTo(h);
        await w.ledger.syncCreditsNanos(f.id.address, paymentCode: f.id.paymentCode);
      }
    }

    await extendTo(f.tip);
    same('first follow', settled: false);
    final h = f.tip + 1;
    await mineAt(h);
    same('mined at $h', settled: false);
    await extendTo(h + 1);
    same('one block on', settled: false);
    for (final w in [stay, back]) {
      chains[w.ledger]!.reorgFrom(h, newTip: h + 3);
      w.pool.chainTags = const [];
      await w.ledger.syncCreditsNanos(f.id.address, paymentCode: f.id.paymentCode);
    }
    same('reorged out', settled: false);
    final h2 = h + 4;
    await mineAt(h2);
    same('mined again at $h2', settled: false);
    final floor = h2 + ShearLedger.spendableConfirmations;
    final ready = fs1ReadyHeight(h2)! - 1;
    final last = (floor > ready ? floor : ready) + 4;
    var settledSeen = false;
    for (var at = h2 + 1; at <= last; at++) {
      await extendTo(at);
      final settled = f.spendable(stay.ledger) == whole;
      settledSeen = settledSeen || settled;
      same('block $at', settled: settledSeen);
    }
    expect(settledSeen, isTrue, reason: 'the merge output matured');
    expect(blocks, greaterThan(12));
  }, timeout: const Timeout(Duration(minutes: 20)));
}
