// Unlock header trust (owner answer, combined-1120, 26 Nov: "Trust the MAC'd
// file"). At unlock the checked-header window saved beside the wallet file is
// adopted on its MAC: the saved headers are not hashed again, so the book tip
// and Spendable are there at once. Everything else the load checks stays:
// the MAC (a file from another wallet or with one byte changed is not
// trusted), the pin the file is sealed to, the link of each saved header to
// the one below it (prev hash, times, ASERT bits, MTP, the saved id meets the
// target). New headers from the node are hashed and checked as before.
//
// Cases:
//  - a 1,000-note wallet: zero header hashes at bind, the tip and Spendable
//    counted before any header hash, in the test-mode load and in the
//    production (off-UI) load; the same Spendable, notes, tip and header ids
//    as the wallet that checked them (each id is the ShearHash of its header);
//  - a window with one byte flipped, or sealed by another wallet: not
//    trusted, the file is dropped and the next walk hashes every header again;
//  - a window sealed to another pin, or whose rows do not link (to the pin,
//    or inside the window): refused as the load refuses it today;
//  - a new block after unlock: its header is hashed (one hash) and checked; a
//    new header that misses its target is refused.
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_admit.dart';
import 'package:shear_wallet/shear_ctf.dart' show headerFromHex;
import 'package:shear_wallet/shear_hash.dart' show shearHashV3, shearMeetsTarget;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_vault_reward.dart' show hiddenChangeNote;

import 'support/sealed_book.dart';
import 'support/scanned_book.dart';

const _nanos = 200000000;
const _tip = 30;
const _notesCount = 1000;

final ShearIdentity _id = createIdentity();
final Uint8List _seed = seedOf(_id);

String _hex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

Future<List<Map<String, dynamic>>> _makeNotes(String dest, int n) async {
  final seed = _seed;
  Future<List<Map<String, dynamic>>> lane(int from, int to) => Isolate.run(() {
        final d20 = hash20FromAddress(dest)!;
        final base = admitPub(admitBaseScalar(seed));
        final out = <Map<String, dynamic>>[];
        for (var i = from; i < to; i++) {
          final note = hiddenChangeNote(_nanos, d20, spendSeed: seed, admitBase: base);
          if (note == null) throw StateError('admit library not loaded');
          out.add({
            ...note,
            'address': dest,
            'dest': dest,
            'kind': 'send',
            'nanos': _nanos,
            'spendSeed': seed,
            'verified': true,
            'height': 1 + (i % 8),
            'bodyProven': true,
          });
        }
        return out;
      });
  final mid = n ~/ 2;
  final parts = await Future.wait([lane(0, mid), lane(mid, n)]);
  return [...parts[0], ...parts[1]];
}

/// The wallet as it was saved: its notes, its checked headers to [_tip] in
/// the file beside it, and what it showed.
class _Saved {
  _Saved(this.dir, this.pool, this.chain);
  final Directory dir;
  final SealedNotePool pool;
  final BodyChain chain;
  late String store;
  late int notes;
  late int spendableNanos;
  late int tip;
  late Map<int, String> ids;
  // As the session file keeps them (the types the ledger exports).
  late dynamic dests, stealth, openedProofs, sessionNotes, lockDebits, merges, leaves;
  late dynamic sealedHeight, scanTo, notesCovered, bodyProof, genesis;
}

Future<_Saved> _seal({required int notes, int tip = _tip}) async {
  final dir = Directory.systemTemp.createTempSync('shear-unlock-trust-');
  final pool = SealedNotePool();
  final chain = BodyChain(tip: tip);
  final w = _Saved(dir, pool, chain)..store = '${dir.path}/verified-headers.json';
  final a = ShearLedger(pool: pool)..bindIdentity(_id);
  pool.follow = a;
  a.spendSeed = _seed;
  a.autoConsolidate = false;
  final dest = a.allocateReceiveDest(_id.address, paymentCode: _id.paymentCode);
  for (final note in await _makeNotes(dest, notes)) {
    a.rememberNote(Map<String, dynamic>.from(note));
    pool.addLive(note, note['height'] as int);
  }
  a.pinTestBook();
  pool.bodyChain = chain;
  chain.bindClock(a);
  a.bindHeaderStore(w.store);
  expect(await a.catchUpVerifiedChain(tip, fetch: chain.fetch), tip, reason: a.headerSyncError);
  if (notes > 0) {
    a.noteLiveHeight(_tip);
    a.settleTo(_tip);
    a.scanToTip();
    a.recheckRestFrameSpendableNanos(_id.address, paymentCode: _id.paymentCode);
  }
  w.dests = a.exportedDests();
  w.stealth = a.exportStealthDests();
  w.sealedHeight = a.savedRestoreTip;
  w.genesis = a.chainGenesis;
  w.openedProofs = a.exportOpenedProofs();
  w.sessionNotes = a.exportNotesForSession();
  w.lockDebits = a.exportLockDebitRows();
  w.merges = a.exportMergesForSession();
  w.notesCovered = a.notesCovered;
  w.bodyProof = a.bodyProofRequired;
  w.scanTo = a.bodyScanTo;
  w.leaves = a.exportProvenLeaves();
  w.notes = a.notes.length;
  w.spendableNanos = a.spendableOwnedNanos(_id.address, paymentCode: _id.paymentCode).toInt();
  w.tip = a.bookTip;
  w.ids = a.debugCheckedHeaderIds;
  expect(File(w.store).existsSync(), isTrue, reason: 'the checked headers were saved beside the wallet');
  return w;
}

/// A copy of the saved header file for one case.
String _copy(_Saved w, String name) {
  final path = '${w.dir.path}/$name-verified-headers.json';
  File(w.store).copySync(path);
  return path;
}

/// Seal [path] again with this wallet's MAC after [edit], as the wallet's own
/// save does (the file's MAC key is derived from the spend seed).
void _reseal(String path, Uint8List seed, void Function(Map<String, dynamic> doc) edit) {
  final doc = Map<String, dynamic>.from(jsonDecode(File(path).readAsStringSync()) as Map);
  edit(doc);
  final rows = [
    for (final r in doc['rows'] as List) {'h': r['h'], 't': r['t'], 'hdr': r['hdr'], 'id': r['id']},
  ]..sort((a, b) => (a['h'] as int).compareTo(b['h'] as int));
  final body = jsonEncode({
    'v': 2,
    'pin': doc['pin'].toString().toLowerCase(),
    'priors': doc['priors'],
    'work': doc['work'],
    'rows': rows,
  });
  final key = Hmac(sha256, utf8.encode('shear-verified-headers-v1')).convert(seed).bytes;
  doc['mac'] = Hmac(sha256, key).convert(utf8.encode(body)).toString();
  File(path).writeAsStringSync(jsonEncode(doc));
}

/// One byte of the header saved at [height] flipped, at byte [at].
void _flipHeaderByte(Map<String, dynamic> doc, int height, int at) {
  for (final r in doc['rows'] as List) {
    if (r['h'] != height) continue;
    final hex = r['hdr'] as String;
    final b = int.parse(hex.substring(at * 2, at * 2 + 2), radix: 16) ^ 0x01;
    r['hdr'] = hex.substring(0, at * 2) + b.toRadixString(16).padLeft(2, '0') + hex.substring(at * 2 + 2);
    return;
  }
  fail('no saved row at $height');
}

class _Open {
  _Open(this.ledger);
  final ShearLedger ledger;
  int hashesAtBind = 0;
  int tipAtBind = 0;
  int hashesAtSpendable = 0;
  int spendableNanos = 0;
}

/// The unlock: identity, pin, the header file beside the wallet, then the
/// saved wallet restored and Spendable counted, with no await in between.
_Open _unlock(_Saved w, String store, {ShearIdentity? as, bool restore = true}) {
  final id = as ?? _id;
  final b = ShearLedger(pool: w.pool)..bindIdentity(id);
  final o = _Open(b);
  b.pinTestBook();
  w.chain.bindClock(b);
  final h0 = b.headerHashCount;
  b.bindHeaderStore(store);
  o.hashesAtBind = b.headerHashCount - h0;
  o.tipAtBind = b.bookTip;
  if (!restore) return o;
  b.prepareFullWalletUnlock();
  b.bindIdentity(id);
  b.bindVaultDest(restFrame: id.address, viewKey: id.viewKey);
  b.restoreDests(w.dests);
  b.restoreStealthDests(w.stealth);
  b.restoreSealedTip(w.sealedHeight, genesis: w.genesis);
  b.restoreOpenedProofs(w.openedProofs);
  b.restoreSessionNotes(w.sessionNotes, covered: w.notesCovered, paymentCode: id.paymentCode);
  b.restoreSessionMerges(w.merges);
  b.restoreSessionLockDebits(w.lockDebits);
  b.restoreBodyScan(required: w.bodyProof, scanTo: w.scanTo, leaves: w.leaves);
  b.applyPendingForkPoint();
  o.spendableNanos = b.spendableOwnedNanos(id.address, paymentCode: id.paymentCode).toInt();
  o.hashesAtSpendable = b.headerHashCount - h0;
  return o;
}

/// Every saved header's id, as the file holds it, against ShearHash of the
/// header (hashed here, by the test, not by the ledger).
void _idsAreHashes(Map<int, String> ids, String store, String reason) {
  expect(ids, isNotEmpty, reason: reason);
  for (final e in ids.entries) {
    final digest = shearHashV3(_headerAtFromFile(store, e.key));
    expect(digest, isNotNull, reason: 'ShearHash loaded');
    expect(e.value, _hex(digest!), reason: '$reason: the id at ${e.key} is the hash of its header');
  }
}

final Map<String, Map<int, Uint8List>> _fileHeaders = {};
Uint8List _headerAtFromFile(String store, int h) {
  final m = _fileHeaders.putIfAbsent(store, () {
    final doc = jsonDecode(File(store).readAsStringSync()) as Map;
    return {for (final r in doc['rows'] as List) r['h'] as int: headerFromHex(r['hdr'] as String)!};
  });
  return m[h]!;
}

void main() {
  late _Saved big;
  late _Saved small;
  // A window short enough to keep every row from the one after the pin.
  late _Saved short;
  final other = createIdentity();

  setUpAll(() async {
    big = await _seal(notes: _notesCount);
    small = await _seal(notes: 0);
    short = await _seal(notes: 0, tip: 20);
  });
  tearDownAll(() {
    debugSealedAdoptOffUi = false;
    for (final d in [big.dir, small.dir, short.dir]) {
      if (d.existsSync()) d.deleteSync(recursive: true);
    }
  });
  tearDown(() => debugSealedAdoptOffUi = false);

  for (final offUi in const [false, true]) {
    final mode = offUi ? 'production (off-UI) load' : 'test-mode load';
    test('1,000-note unlock, $mode: no saved header hashed, tip and Spendable at once, equal to the checked wallet',
        () {
      debugSealedAdoptOffUi = offUi;
      expect(big.notes, greaterThanOrEqualTo(_notesCount), reason: 'the saved wallet holds 1,000 notes');
      expect(big.tip, _tip);
      final store = _copy(big, offUi ? 'prod' : 'test');
      final o = _unlock(big, store);
      // ignore: avoid_print
      print('UNLOCK_TRUST mode=${offUi ? 'offui' : 'test'} notes=${o.ledger.notes.length} '
          'hashesAtBind=${o.hashesAtBind} tipAtBind=${o.tipAtBind} hashesAtSpendable=${o.hashesAtSpendable} '
          'spendableNanos=${o.spendableNanos} savedSpendableNanos=${big.spendableNanos}');
      expect(o.hashesAtBind, 0, reason: 'no saved header is hashed again at bind');
      expect(o.tipAtBind, _tip, reason: 'the book tip comes from the MAC-checked window at once');
      expect(o.hashesAtSpendable, 0, reason: 'Spendable is counted before any header hash');
      expect(o.spendableNanos, big.spendableNanos, reason: 'the same Spendable as the wallet that checked them');
      expect(o.ledger.notes.length, big.notes, reason: 'the same notes');
      expect(o.ledger.bookTip, big.tip, reason: 'the same tip');
      final ids = o.ledger.debugCheckedHeaderIds;
      expect(ids, big.ids, reason: 'the same checked header ids as the wallet that hashed them');
      _idsAreHashes({for (final e in ids.entries) if (e.key > kTestBookPinHeight) e.key: e.value}, store,
          'adopted window');
    }, timeout: const Timeout(Duration(minutes: 30)));
  }

  test('resealed with this wallet\'s MAC and no change: still trusted (the reseal is the wallet\'s own)', () {
    final store = _copy(small, 'same');
    _reseal(store, _seed, (_) {});
    final o = _unlock(small, store, restore: false);
    expect(o.hashesAtBind, 0);
    expect(o.tipAtBind, _tip);
  });

  test('one byte flipped in a saved header: the MAC fails, not trusted, the walk hashes every header again',
      () async {
    final store = _copy(small, 'flip');
    final doc = Map<String, dynamic>.from(jsonDecode(File(store).readAsStringSync()) as Map);
    // A byte of the merkle root of header 20: the links, times and bits stay.
    _flipHeaderByte(doc, 20, 36);
    File(store).writeAsStringSync(jsonEncode(doc));
    final o = _unlock(small, store, restore: false);
    expect(o.tipAtBind, kTestBookPinHeight, reason: 'a window whose MAC fails is not adopted');
    expect(File(store).existsSync(), isFalse, reason: 'the file is dropped as today');
    final h0 = o.ledger.headerHashCount;
    expect(await o.ledger.catchUpVerifiedChain(_tip, fetch: small.chain.fetch), _tip,
        reason: o.ledger.headerSyncError);
    expect(o.ledger.headerHashCount - h0, _tip - kTestBookPinHeight,
        reason: 'every header above the pin is hashed and checked again');
  });

  test('a window sealed by another wallet: the MAC fails, not trusted', () {
    final store = _copy(small, 'other');
    final o = _unlock(small, store, as: other, restore: false);
    expect(o.tipAtBind, kTestBookPinHeight, reason: 'another wallet\'s window is not adopted');
    expect(o.hashesAtBind, 0);
    expect(File(store).existsSync(), isFalse, reason: 'the file is dropped as today');
  });

  test('a window sealed to another pin: refused', () {
    final store = _copy(small, 'pin');
    _reseal(store, _seed, (doc) => doc['pin'] = _hex(List<int>.filled(32, 7)));
    final o = _unlock(small, store, restore: false);
    expect(o.tipAtBind, kTestBookPinHeight, reason: 'a window sealed to another pin is not adopted');
    expect(File(store).existsSync(), isFalse, reason: 'the file is dropped as today');
  });

  test('a window whose first row does not link to the pin: nothing adopted', () {
    final store = _copy(short, 'nolink');
    final doc = jsonDecode(File(store).readAsStringSync()) as Map;
    expect((doc['rows'] as List).first['h'], kTestBookPinHeight + 1, reason: 'the window starts above the pin');
    // The prev hash of the first saved header (bytes 4..35), sealed again.
    _reseal(store, _seed, (d) => _flipHeaderByte(d, kTestBookPinHeight + 1, 4));
    final control = _copy(short, 'nolink-control');
    final c = _unlock(short, control, restore: false);
    expect(c.tipAtBind, 20, reason: 'the same window unchanged is adopted');
    final o = _unlock(short, store, restore: false);
    expect(o.tipAtBind, kTestBookPinHeight, reason: 'a window that does not link to the pin is not adopted');
  });

  test('a window broken inside (row 20 does not link to row 19): adopted only below the break', () {
    final store = _copy(small, 'midlink');
    _reseal(store, _seed, (d) => _flipHeaderByte(d, 20, 4));
    final o = _unlock(small, store, restore: false);
    expect(o.tipAtBind, 19, reason: 'the rows above a broken link are not adopted');
  });

  test('a new block after unlock: its header is hashed once and checked; a header off its target is refused',
      () async {
    final chain = BodyChain(tip: _tip);
    final store = _copy(small, 'next');
    final o = _unlock(small, store, restore: false);
    expect(o.hashesAtBind, 0);
    expect(o.tipAtBind, _tip);
    final b = o.ledger;

    // A header at 31 that links to 30 and misses the target.
    chain.extendTo(_tip + 1);
    chain.bindClock(b);
    final good = chain.headerAt(_tip + 1);
    Uint8List? bad;
    for (var i = 0; i < 64 && bad == null; i++) {
      final h = Uint8List.fromList(good);
      h[36] ^= (i + 1);
      final d = shearHashV3(h)!;
      if (!shearMeetsTarget(d, chain.pin.bits)) bad = h;
    }
    expect(bad, isNotNull, reason: 'a header that misses the 4-bit floor');
    var h0 = b.headerHashCount;
    await b.catchUpVerifiedChain(_tip + 1,
        fetch: (from, to) async => [
              for (var h = from; h <= to; h++) (height: h, header: h == _tip + 1 ? bad! : chain.headerAt(h)),
            ]);
    expect(b.bookTip, _tip, reason: 'a new header off its target is refused');
    expect(b.headerHashCount - h0, greaterThanOrEqualTo(1), reason: 'the new header was hashed');

    final c = _unlock(small, _copy(small, 'next2'), restore: false).ledger;
    h0 = c.headerHashCount;
    chain.bindClock(c);
    expect(await c.catchUpVerifiedChain(_tip + 1, fetch: chain.fetch), _tip + 1, reason: c.headerSyncError);
    expect(c.headerHashCount - h0, 1, reason: 'one hash for the one new header');
    expect(c.debugCheckedHeaderIds[_tip + 1], _hex(shearHashV3(good)!), reason: 'its id is its hash');
  });
}
