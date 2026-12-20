import 'dart:typed_data';

import 'shear_note.dart';
import 'shear_ristretto.dart';

/// A node that still answers `send_unavailable` (a pre-FS-1 build). Sends
/// prove with the FS-1 full-set spend in shear_fs1.dart.
const String kErrSendUnavailable = 'send unavailable until FS-1';

final admitXDst = utf8Bytes('shear-admit-x-v1');
final admitHpDst = utf8Bytes('shear-admit-Hp');

int kindByte(String? kind) {
  switch (kind) {
    case 'hash':
      return 1;
    case 'pot':
      return 2;
    case 'finder-fee':
      return 3;
    case 'reserve-fee':
      return 4;
    case 'dummy':
      return 5;
    default:
      return 0;
  }
}

Element hp(Element p) => hashToRistretto(pointBytes(p), admitHpDst);

Uint8List hpBytes(Uint8List p) => fromHashBytes(expandMessageXmd(p, admitHpDst, 64));

Element admitPub(Scalar x) => mulG(x);

/// [admitPub] as its 32 bytes, straight from the multiply: the same bytes as
/// `pointBytes(admitPub(x))` without building and encoding an Element (LAG-6:
/// 17 ms against 0.07 ms per admit-key match in the note scan).
Uint8List admitPubBytes(Scalar x) => mulGBytes(scalarBytes(x));

Element spendTagPoint(Scalar x, Element p) => mulEl(hp(p), x);

/// The spend tag x·Hp(x·G) as bytes, from the native multiplies (LAG-6): the
/// same bytes as `pointBytes(spendTagPoint(x, admitPub(x)))`, which decoded
/// and encoded three points in Dart on the way (about 100 ms a note).
Uint8List spendTagBytes(Scalar x) {
  final xb = scalarBytes(x);
  return mulBytes(hpBytes(mulGBytes(xb)), xb);
}

Scalar admitBaseScalar(Uint8List spendSeed) {
  return hashToScalar([admitXDst, utf8Bytes('base'), spendSeed]);
}

Scalar admitDelta(Map<String, dynamic> note) {
  final nc = note['noteCommit'];
  final c = note['commit'];
  if (nc is! Uint8List || c is! Uint8List) throw StateError('note');
  return hashToScalar([
    admitXDst,
    utf8Bytes('note'),
    nc,
    c,
    Uint8List.fromList([kindByte(note['kind'] as String?)]),
  ]);
}

Scalar admitScalarFromSeed(Uint8List spendSeed, Map<String, dynamic> note) {
  return scalarAdd(admitBaseScalar(spendSeed), admitDelta(note));
}

Element admitPubFromBase(Element B, Map<String, dynamic> note) {
  return addEl(B, mulG(admitDelta(note)));
}

Uint8List admitBaseBytes(Uint8List spendSeed) =>
    pointBytes(admitPub(admitBaseScalar(spendSeed)));

/// Canonical non-identity Ristretto255 point, or null.
Element? canonicalNonIdentity(Uint8List? raw) {
  if (raw == null || raw.length != 32) return null;
  try {
    final p = Element.newElement();
    p.setCanonicalBytes(raw);
    final back = pointBytes(p);
    if (back.length != 32) return null;
    for (var i = 0; i < 32; i++) {
      if (back[i] != raw[i]) return null;
    }
    if (elementEq(p, ristrettoZero())) return null;
    return p;
  } catch (_) {
    return null;
  }
}

bool _zero32(Uint8List b) {
  for (final x in b) {
    if (x != 0) return false;
  }
  return true;
}

/// [canonicalNonIdentity] as a yes or no on the bytes. With libsodium
/// loaded its own canonical-encoding check answers (the same verdict as the
/// Dart decode for every input: ristretto_native_equiv_test), with no Dart
/// big-integer decode and encode; the identity is the all-zero encoding.
bool canonicalNonIdentityBytes(Uint8List? raw) {
  if (raw == null || raw.length != 32) return false;
  final valid = nativeValidPoint(raw);
  if (valid == null) return canonicalNonIdentity(raw) != null;
  return valid && !_zero32(raw);
}

/// N-1. The shear-fs1 leaf predicate: admitPub, commit, and Hp(admitPub)
/// each decode to a non-identity point. A wallet credits a note only after this.
///
/// LAG-6: the answer is a pure function of the two byte strings, and one
/// evaluation costs about 42 ms (point decodes in Dart). A note is asked at
/// every hand from scan to book, so the answer is remembered per
/// (admitPub, commit), bounded; [noteIsFs1LeafUncached] is the predicate.
bool noteIsFs1Leaf(Uint8List? admitPub, Uint8List? commit) {
  if (admitPub == null || commit == null || admitPub.length != 32 || commit.length != 32) {
    return noteIsFs1LeafUncached(admitPub, commit);
  }
  final key = String.fromCharCodes(admitPub) + String.fromCharCodes(commit);
  final known = _fs1LeafMemo[key];
  if (known != null) return known;
  final answer = noteIsFs1LeafUncached(admitPub, commit);
  if (_fs1LeafMemo.length >= _kFs1LeafMemoCap) _fs1LeafMemo.remove(_fs1LeafMemo.keys.first);
  _fs1LeafMemo[key] = answer;
  return answer;
}

const int _kFs1LeafMemoCap = 8192;

/// Seeds [noteIsFs1Leaf]'s memo with the answer a worker isolate gave for
/// the same bytes (the seal worker answers it for the outputs it makes), so
/// the caller never evaluates it again for them.
void rememberFs1Leaf(Uint8List admitPub, Uint8List commit, bool answer) {
  if (admitPub.length != 32 || commit.length != 32) return;
  final key = String.fromCharCodes(admitPub) + String.fromCharCodes(commit);
  if (!_fs1LeafMemo.containsKey(key) && _fs1LeafMemo.length >= _kFs1LeafMemoCap) {
    _fs1LeafMemo.remove(_fs1LeafMemo.keys.first);
  }
  _fs1LeafMemo[key] = answer;
}
final Map<String, bool> _fs1LeafMemo = <String, bool>{};

/// r46e PA46e-1: the memo's keys are the notes a wallet asked about: its own
/// (admitPub, commit) pairs and the outputs it paid. A wallet that is
/// forgotten leaves none of them in this isolate (the ledger's forget calls
/// this, in the UI isolate and in the follow service).
void forgetFs1LeafMemo() => _fs1LeafMemo.clear();

/// Evaluations of the leaf predicate itself (tests read it).
int debugFs1LeafEvals = 0;

/// The shear-fs1 leaf predicate, evaluated.
bool noteIsFs1LeafUncached(Uint8List? admitPub, Uint8List? commit) {
  debugFs1LeafEvals++;
  // noteOpen (25 Nov): the same three checks on bytes: admitPub and commit
  // canonical and not the identity, and Hp(admitPub) (libsodium from_hash of
  // the same expand_message bytes) not the identity.
  if (!canonicalNonIdentityBytes(admitPub)) return false;
  if (!canonicalNonIdentityBytes(commit)) return false;
  return !_zero32(hpBytes(admitPub!));
}

/// The leaf predicate in Dart big-integer code, as before noteOpen (tests
/// compare the byte form with it).
bool noteIsFs1LeafReference(Uint8List? admitPub, Uint8List? commit) {
  if (canonicalNonIdentity(admitPub) == null) return false;
  if (canonicalNonIdentity(commit) == null) return false;
  if (admitPub == null) return false;
  final hp = hashToRistretto(admitPub, admitHpDst);
  return !elementEq(hp, ristrettoZero());
}

Map<String, dynamic> attachAdmitPub(
  Map<String, dynamic> vout, {
  Uint8List? spendSeed,
  Element? admitBase,
  BigInt? v,
}) {
  if (vout['commit'] is! Uint8List) return vout;
  var out = Map<String, dynamic>.from(vout);
  if (out['admitPub'] is! Uint8List || (out['admitPub'] as Uint8List).length != 32) {
    if (spendSeed != null) {
      final x = admitScalarFromSeed(spendSeed, out);
      out['admitPub'] = pointBytes(admitPub(x));
    } else if (admitBase != null) {
      out['admitPub'] = pointBytes(admitPubFromBase(admitBase, out));
    } else {
      out['admitPub'] = pointBytes(admitPub(randomScalar()));
    }
  }
  if (admitBase != null) out = wrapNoteBlind(out, admitBase, v: v);
  return out;
}

/// Index of this seed's note in the admit set. A note that carries its key
/// is matched only under an x that reproduces it (either form); one without
/// a key is looked up under the public delta.
int fluxsetIndexOf(
  List<Uint8List> pubs,
  Uint8List spendSeed,
  Map<String, dynamic> note, {
  int receiveEnd = kAdmitReceiveIndexEnd,
}) {
  final x = note['admitPub'] != null
      ? ownAdmitScalar(spendSeed, note, receiveEnd: receiveEnd)
      : admitScalarFromSeed(spendSeed, note);
  if (x == null) return -1;
  final want = pointBytes(admitPub(x));
  for (var i = 0; i < pubs.length; i++) {
    if (pubs[i].length == want.length && _eq(pubs[i], want)) return i;
  }
  return -1;
}

bool _eq(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}


final admitXDst2 = utf8Bytes('shear-admit-x-v2');

// R98, ADMIT_KEY=secret-delta-v2+base-per-index (formulas in crypto/admit.js).
// Receive code j (j < kAdmitIndexChange), the change role and the lock payout
// role each have their own base:
//   x_base_j = hashToScalar("shear-admit-x-v1" || "base-at" || seed || u32le(j))
// The unindexed base of [admitBaseScalar] stays the mining base. A
// wallet-built output to base B is wrapped first (rEph = e·G, shared = e·B)
// and keyed P = B + delta2·G with
//   delta2 = hashToScalar("shear-admit-x-v2" || "note" || shared || noteCommit || C || kind);
// the payee forms shared = x_base·rEph. Chain-built outputs keep the public delta.
const int kAdmitIndexChange = 0x80000000;
const int kAdmitIndexLockPayout = 0x80000001;

/// Receive codes a wallet looks for unless asked for more: code 0.
const int kAdmitReceiveIndexEnd = 1;

Uint8List _u32le(int index) {
  if (index < 0 || index > 0xffffffff) throw ArgumentError('admit_index');
  return Uint8List.fromList([index & 0xff, (index >> 8) & 0xff, (index >> 16) & 0xff, (index >> 24) & 0xff]);
}

Scalar admitBaseScalarAt(Uint8List spendSeed, int index) =>
    hashToScalar([admitXDst, utf8Bytes('base-at'), spendSeed, _u32le(index)]);

Uint8List admitBaseBytesAt(Uint8List spendSeed, int index) => pointBytes(admitPub(admitBaseScalarAt(spendSeed, index)));

Scalar admitDeltaV2(Uint8List shared, Map<String, dynamic> note) {
  final nc = note['noteCommit'];
  final c = note['commit'];
  if (nc is! Uint8List || c is! Uint8List || shared.length != 32) throw StateError('note');
  return hashToScalar([
    admitXDst2,
    utf8Bytes('note'),
    shared,
    nc,
    c,
    Uint8List.fromList([kindByte(note['kind'] as String?)]),
  ]);
}

Element admitPubFromShared(Element admitBase, Uint8List shared, Map<String, dynamic> note) =>
    addEl(admitBase, mulG(admitDeltaV2(shared, note)));

/// Wrap a wallet-built output to dest base [admitBase] and key it with the
/// secret delta of that wrap. Throws when the output carries no blind or is
/// wrapped already.
Map<String, dynamic> attachWalletAdmitPub(Map<String, dynamic> vout, {required Element admitBase, BigInt? v}) {
  if (vout['commit'] is! Uint8List) return vout;
  final keyed = wrapNoteBlindKeyed(vout, admitBase, v: v);
  final shared = keyed.shared;
  if (shared == null) throw StateError('admit_wrap');
  final out = Map<String, dynamic>.from(keyed.note);
  out['admitPub'] = pointBytes(admitPubFromShared(admitBase, shared, out));
  return out;
}

/// One base a seed's notes are keyed under. [index] is null for the mining
/// base. Only bases with [publicDelta] take chain-built outputs.
class AdmitBase {
  const AdmitBase(this.index, this.xBase, {required this.publicDelta});
  final int? index;
  final Scalar xBase;
  final bool publicDelta;
}

/// The bases in the order they are tried: the mining base, receive codes
/// 0..[receiveEnd]-1, the change and lock payout roles.
List<AdmitBase> admitBaseCandidates(Uint8List spendSeed, {int receiveEnd = kAdmitReceiveIndexEnd}) {
  final end = receiveEnd < 0 ? 0 : (receiveEnd > kAdmitIndexChange ? kAdmitIndexChange : receiveEnd);
  return [
    AdmitBase(null, admitBaseScalar(spendSeed), publicDelta: true),
    for (var j = 0; j < end; j++) AdmitBase(j, admitBaseScalarAt(spendSeed, j), publicDelta: true),
    for (final j in const [kAdmitIndexChange, kAdmitIndexLockPayout])
      AdmitBase(j, admitBaseScalarAt(spendSeed, j), publicDelta: false),
  ];
}

/// The key of a note a seed owns: x·G is the note's admitPub. [form] 1 is
/// the public delta, 2 the secret one; [kind] is the label it was keyed under.
class AdmitKey {
  const AdmitKey(this.x, this.xBase, this.index, this.kind, this.form);
  final Scalar x;
  final Scalar xBase;
  final int? index;
  final String? kind;
  final int form;
}

Uint8List? _admitBytes(Object? raw) {
  if (raw is Uint8List) return raw;
  if (raw is List<int>) return Uint8List.fromList(raw);
  if (raw is String && raw.length.isEven && RegExp(r'^[0-9a-fA-F]*$').hasMatch(raw)) {
    return Uint8List.fromList([for (var i = 0; i < raw.length; i += 2) int.parse(raw.substring(i, i + 2), radix: 16)]);
  }
  return null;
}

/// The key of a note this seed owns, or null when no base and form
/// reproduces its admitPub: the note is not this seed's. [kinds] are the
/// labels to try (default: the note's own); [bases] defaults to
/// [admitBaseCandidates].
AdmitKey? ownAdmitKey(
  Uint8List spendSeed,
  Map<dynamic, dynamic> note, {
  int receiveEnd = kAdmitReceiveIndexEnd,
  List<String?>? kinds,
  List<AdmitBase>? bases,
}) {
  final want = _admitBytes(note['admitPub']);
  final nc = _admitBytes(note['noteCommit']);
  final c = _admitBytes(note['commit']);
  if (want == null || want.length != 32 || nc == null || c == null) return null;
  final tries = <String?>[];
  final seen = <int>{};
  for (final k in (kinds == null || kinds.isEmpty) ? <String?>[note['kind'] as String?] : kinds) {
    if (seen.add(kindByte(k))) tries.add(k);
  }
  final list = bases ?? admitBaseCandidates(spendSeed, receiveEnd: receiveEnd);
  for (final b in list) {
    if (!b.publicDelta) continue;
    for (final kind in tries) {
      final x = scalarAdd(b.xBase, admitDelta({'kind': kind, 'noteCommit': nc, 'commit': c}));
      if (_eq(admitPubBytes(x), want)) return AdmitKey(x, b.xBase, b.index, kind, 1);
    }
  }
  final rEph = _admitBytes(note['rEph']);
  if (rEph == null || rEph.length != 32) return null;
  for (final b in list) {
    final Uint8List shared;
    try {
      shared = sharedPointBytes(rEph, b.xBase);
    } catch (_) {
      return null;
    }
    for (final kind in tries) {
      final x = scalarAdd(b.xBase, admitDeltaV2(shared, {'kind': kind, 'noteCommit': nc, 'commit': c}));
      if (_eq(admitPubBytes(x), want)) return AdmitKey(x, b.xBase, b.index, kind, 2);
    }
  }
  return null;
}

Scalar? ownAdmitScalar(
  Uint8List spendSeed,
  Map<dynamic, dynamic> note, {
  int receiveEnd = kAdmitReceiveIndexEnd,
  List<String?>? kinds,
}) =>
    ownAdmitKey(spendSeed, note, receiveEnd: receiveEnd, kinds: kinds)?.x;
