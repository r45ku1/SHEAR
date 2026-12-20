// The token launchpad (R167; docs/qr/R09-QUILL-TOKEN-SPEC.md sections 2.1, 2.2, 2.4, 2.5 and
// 2.7): an addable vortice, not in the wallet by default (C-954). Its logic is the Rust core of
// the wallet's native library (crypto/native/qr/wallet/src/launchpad.rs, C-955); this file binds
// it, and qr_launchpad_panel.dart is the tab over it.
//
// The vortice key, QUILL form: bech32m with the prefix `vort`, its data a version byte (1), the
// program id's length and the program id, and the SHA-384 hash of the vortice's code as this
// wallet ships it (qr_launchpad_code.dart). Nothing is downloaded and nothing is asked of any
// host: the wallet adds the tab only when the key names a program it ships and the hash is the
// hash of the code it holds. The v12 key (`vort1.` and an origin to download from) is refused.
//
// The launchpad never mints SHE (VORTICE_NO_MINT): an issuance under SHE's tag, and SHE or RHO as
// a token's name, are refused by the core.
import 'dart:convert';
import 'dart:ffi';
import 'dart:isolate';
import 'dart:typed_data';

import 'qr_bech32m.dart';
import 'qr_launchpad_code.dart';
import 'qr_suite.dart';
import 'qr_wallet_ffi.dart';

/// The levy ceiling, 0.001 SHE: what every creation and every later issuance pays (C-961, C-962).
final BigInt kQrLevyCapRho = BigInt.from(100000000);

/// The largest maximum supply of a token, in base units (C-960, C-1005).
final BigInt kQrTokenMaxSupply = (BigInt.one << 63) - BigInt.one;
const int kQrTokenDecimalsMax = 18;
const int kQrCreatorPhraseWords = 24;

/// The launchpad never mints SHE.
const bool kQrVorticeNoMint = true;

/// The Rust core's reasons, by the number its C interface returns.
const Map<int, String> kQrLaunchpadReasons = {
  1: 'lp_args',
  2: 'lp_panic',
  10: 'phrase_words',
  11: 'phrase_word',
  12: 'phrase_checksum',
  20: 'token_name',
  21: 'token_name_reserved',
  22: 'token_name_taken',
  23: 'token_tag',
  24: 'token_tag_taken',
  25: 'token_decimals',
  26: 'token_max',
  27: 'token_amount',
  28: 'token_levy',
  29: 'asset',
  30: 'token_unknown',
  31: 'token_auth',
  32: 'token_supply',
  33: 'token_fixed',
  34: 'token_registry',
};

String _reason(int code) => kQrLaunchpadReasons[code] ?? 'lp_code_$code';

typedef _PhraseC = Int32 Function(Pointer<Uint8>, Pointer<Uint8>, Uint32, Pointer<Uint32>);
typedef QrLpPhraseFn = int Function(Pointer<Uint8>, Pointer<Uint8>, int, Pointer<Uint32>);
typedef _TextOutC = Int32 Function(Pointer<Uint8>, Uint32, Pointer<Uint8>);
typedef QrLpTextOutFn = int Function(Pointer<Uint8>, int, Pointer<Uint8>);
typedef _TextC = Int32 Function(Pointer<Uint8>, Uint32);
typedef QrLpTextFn = int Function(Pointer<Uint8>, int);
typedef _KeyTextOutC = Int32 Function(Pointer<Uint8>, Pointer<Uint8>, Uint32, Pointer<Uint8>);
typedef QrLpKeyTextOutFn = int Function(Pointer<Uint8>, Pointer<Uint8>, int, Pointer<Uint8>);
typedef _CreationC = Int32 Function(Pointer<Uint8>, Uint32, Pointer<Uint8>, Uint32, Uint32, Uint64, Uint64, Uint64, Pointer<Uint8>, Pointer<Uint8>);
typedef QrLpCreationFn = int Function(Pointer<Uint8>, int, Pointer<Uint8>, int, int, int, int, int, Pointer<Uint8>, Pointer<Uint8>);
typedef _IssueC = Int32 Function(Pointer<Uint8>, Uint32, Pointer<Uint8>, Uint64, Uint64, Uint32, Pointer<Uint8>);
typedef QrLpIssueFn = int Function(Pointer<Uint8>, int, Pointer<Uint8>, int, int, int, Pointer<Uint8>);
typedef _DiscoverC = Int32 Function(Pointer<Uint8>, Uint32, Pointer<Uint8>, Pointer<Uint8>, Uint32);
typedef QrLpDiscoverFn = int Function(Pointer<Uint8>, int, Pointer<Uint8>, Pointer<Uint8>, int);

/// The launchpad's functions in the wallet's native library. Looked up when first used, so a
/// wallet that never adds the launchpad never asks for them.
class QrLaunchpadLib {
  QrLaunchpadLib._(DynamicLibrary lib)
      : phrase = lib.lookupFunction<_PhraseC, QrLpPhraseFn>('shear_lp_phrase'),
        phraseSecret = lib.lookupFunction<_TextOutC, QrLpTextOutFn>('shear_lp_phrase_secret'),
        nameFault = lib.lookupFunction<_TextC, QrLpTextFn>('shear_lp_name_fault'),
        fingerprint = lib.lookupFunction<_KeyTextOutC, QrLpKeyTextOutFn>('shear_lp_fingerprint'),
        tokenTag = lib.lookupFunction<_KeyTextOutC, QrLpKeyTextOutFn>('shear_lp_token_tag'),
        creationFault = lib.lookupFunction<_CreationC, QrLpCreationFn>('shear_lp_creation_fault'),
        issueFault = lib.lookupFunction<_IssueC, QrLpIssueFn>('shear_lp_issue_fault'),
        discover = lib.lookupFunction<_DiscoverC, QrLpDiscoverFn>('shear_lp_discover');

  final QrLpPhraseFn phrase;
  final QrLpTextOutFn phraseSecret;
  final QrLpTextFn nameFault;
  final QrLpKeyTextOutFn fingerprint;
  final QrLpKeyTextOutFn tokenTag;
  final QrLpCreationFn creationFault;
  final QrLpIssueFn issueFault;
  final QrLpDiscoverFn discover;

  static QrLaunchpadLib? _one;
  static QrLaunchpadLib get instance => _one ??= QrLaunchpadLib._(qrWalletOpenLibrary());
}

/// A creator secret (48 bytes), held until [wipe] fills it with zeros.
class QrCreatorSecret {
  QrCreatorSecret._(this._b);

  /// From the wallet file's hex form.
  factory QrCreatorSecret.fromHex(String hex) => QrCreatorSecret._(Uint8List.fromList(qrHexBytes(hex, 48)));

  final Uint8List _b;
  bool _wiped = false;

  bool get wiped => _wiped;

  Uint8List get bytes {
    if (_wiped) throw QrError('creator_secret_wiped');
    return _b;
  }

  String toHex() => qrHexOf(bytes);

  void wipe() {
    _b.fillRange(0, _b.length, 0);
    _wiped = true;
  }
}

T _call<T>(T Function(QrNativeBuffers b) f) {
  final b = QrNativeBuffers();
  try {
    return f(b);
  } finally {
    b.free();
  }
}

void _check(int code) {
  if (code != 0) throw QrError(_reason(code));
}

/// The 24-word phrase of 32 random bytes (the caller draws them, Random.secure in the tab).
String qrCreatorPhrase(Uint8List entropy) {
  if (entropy.length != 32) throw QrError('creator_entropy');
  return _call((b) {
    final out = b.output(256);
    final n = b.output(4).cast<Uint32>();
    _check(QrLaunchpadLib.instance.phrase(b.input(entropy), out, 256, n));
    return ascii.decode(out.asTypedList(n.value));
  });
}

/// The creator secret of a typed phrase; refused with phrase_words, phrase_word or
/// phrase_checksum. The native buffers that held the phrase and the secret are wiped.
int _stretchesHere = 0;

/// How many creator secrets were stretched on this isolate. Each isolate keeps its own count, so a
/// test can tell that the stretch did not run on the UI isolate.
int get qrCreatorStretchesOnThisIsolate => _stretchesHere;

QrCreatorSecret qrCreatorSecret(String phrase) {
  _stretchesHere++;
  final text = Uint8List.fromList(utf8.encode(phrase));
  try {
    return _call((b) {
      final out = b.output(48);
      _check(QrLaunchpadLib.instance.phraseSecret(b.input(text), text.length, out));
      return QrCreatorSecret._(Uint8List.fromList(out.asTypedList(48)));
    });
  } finally {
    text.fillRange(0, text.length, 0);
  }
}

/// [qrCreatorSecret] on a worker isolate, never the caller's: the stretch is 100,001 SHA-384
/// rounds, and heavy wallet work stays off the UI isolate. The worker hands the 48 bytes back by
/// transfer, not by copy, and wipes its own. A refused phrase comes back as its [QrError].
Future<QrCreatorSecret> qrCreatorSecretAway(String phrase) async {
  final t = await Isolate.run(() => _stretchAway(phrase), debugName: 'creator-stretch');
  return QrCreatorSecret._(t.materialize().asUint8List());
}

TransferableTypedData _stretchAway(String phrase) {
  final s = qrCreatorSecret(phrase);
  try {
    return TransferableTypedData.fromList([s.bytes]);
  } finally {
    s.wipe();
  }
}

Uint8List _name(String name) => Uint8List.fromList(utf8.encode(name));

/// Why a name is not a token's name (token_name, token_name_reserved), or null.
String? qrTokenNameFault(String name) {
  final n = _name(name);
  if (n.length > 255) return 'token_name';
  final code = _call((b) => QrLaunchpadLib.instance.nameFault(b.input(n), n.length));
  return code == 0 ? null : _reason(code);
}

Uint8List qrTokenFingerprint(QrCreatorSecret secret, String name) {
  final n = _name(name);
  return _call((b) {
    final out = b.output(48);
    _check(QrLaunchpadLib.instance.fingerprint(b.input(secret.bytes), b.input(n), n.length, out));
    return Uint8List.fromList(out.asTypedList(48));
  });
}

Uint8List qrTokenTag(Uint8List fingerprint, String name) {
  final n = _name(name);
  return _call((b) {
    final out = b.output(48);
    _check(QrLaunchpadLib.instance.tokenTag(b.input(qrNeed48(fingerprint, 'token_fp')), b.input(n), n.length, out));
    return Uint8List.fromList(out.asTypedList(48));
  });
}

/// One token's registry entry (R09 2.2): public.
class QrTokenEntry {
  const QrTokenEntry({required this.name, required this.tag, required this.fingerprint, required this.decimals, required this.max, required this.issued});
  final String name;
  final Uint8List tag;
  final Uint8List fingerprint;
  final int decimals;
  final BigInt max;
  final BigInt issued;

  /// The entry on the core's C interface (126 bytes).
  Uint8List encode() {
    final n = _name(name);
    if (n.length > 12) throw QrError('token_name');
    final out = Uint8List(126);
    out[0] = n.length;
    out.setRange(1, 1 + n.length, n);
    out.setRange(13, 61, qrNeed48(tag, 'token_tag'));
    out.setRange(61, 109, qrNeed48(fingerprint, 'token_fp'));
    out[109] = decimals;
    out.setRange(110, 118, qrU64le(max, 'token_max'));
    out.setRange(118, 126, qrU64le(issued, 'token_issued'));
    return out;
  }
}

/// The token registry the wallet reads from the chain. Until the chain keeps one (R10: the
/// `tokenRoot` and the `issue` kind are not on the launch chain) it is [QrTokenRegistry.unknown]:
/// no token's name, decimals or figure is shown, since they come from the registry or from
/// nowhere (R09 2.7).
class QrTokenRegistry {
  const QrTokenRegistry.unknown()
      : known = false,
        entries = const [];
  const QrTokenRegistry.of(this.entries) : known = true;

  final bool known;
  final List<QrTokenEntry> entries;

  Uint8List encode() {
    final out = BytesBuilder();
    for (final e in entries) {
      out.add(e.encode());
    }
    return out.toBytes();
  }

  QrTokenEntry? byTag(Uint8List tag) {
    for (final e in entries) {
      if (_same(e.tag, tag)) return e;
    }
    return null;
  }
}

bool _same(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

int _u64(BigInt v, String what) {
  if (v.isNegative || v > qrU64Max) throw QrError(what);
  return v.toSigned(64).toInt();
}

/// Why a node would refuse this creation, or null: the name, decimals, maximum, amount, the tag
/// worked out from this creator's fingerprint, and the levy ceiling, against the registry.
String? qrCreationFault(QrTokenRegistry registry, {required String name, required int decimals, required BigInt max, required BigInt amount, required QrCreatorSecret secret}) {
  final nameFault = qrTokenNameFault(name);
  if (nameFault != null) return nameFault;
  if (decimals < 0 || decimals > kQrTokenDecimalsMax) return 'token_decimals';
  if (max.isNegative || max > qrU64Max) return 'token_max';
  if (amount.isNegative || amount > qrU64Max) return 'token_supply';
  final fp = qrTokenFingerprint(secret, name);
  final tag = qrTokenTag(fp, name);
  final reg = registry.encode();
  final n = _name(name);
  final code = _call((b) => QrLaunchpadLib.instance.creationFault(
      b.input(reg), reg.length, b.input(n), n.length, decimals, _u64(max, 'token_max'), _u64(amount, 'token_supply'), _u64(kQrLevyCapRho, 'token_levy'), b.input(fp), b.input(tag)));
  return code == 0 ? null : _reason(code);
}

/// Why a node would refuse this later issuance by this creator, or null.
String? qrIssueFault(QrTokenRegistry registry, {required Uint8List tag, required BigInt amount, required QrCreatorSecret secret}) {
  if (amount.isNegative || amount > qrU64Max) return 'token_supply';
  final reg = registry.encode();
  final code = _call((b) => QrLaunchpadLib.instance.issueFault(
      b.input(reg), reg.length, b.input(qrNeed48(tag, 'token_tag')), _u64(amount, 'token_supply'), _u64(kQrLevyCapRho, 'token_levy'), 0, b.input(secret.bytes)));
  return code == 0 ? null : _reason(code);
}

/// The registry's tokens this creator made (R09 2.4: the secret hashed with each name).
List<QrTokenEntry> qrDiscoverTokens(QrTokenRegistry registry, QrCreatorSecret secret) {
  if (registry.entries.isEmpty) return const [];
  final reg = registry.encode();
  final n = registry.entries.length;
  final mine = _call((b) {
    final out = b.output(n);
    _check(QrLaunchpadLib.instance.discover(b.input(reg), reg.length, b.input(secret.bytes), out, n));
    return Uint8List.fromList(out.asTypedList(n));
  });
  return [
    for (var i = 0; i < n; i++)
      if (mine[i] == 1) registry.entries[i],
  ];
}

/// Base units as text with the token's decimals (C-590: integers from chain to screen).
String qrTokenUnitsText(BigInt units, int decimals) {
  if (units.isNegative || decimals < 0 || decimals > kQrTokenDecimalsMax) throw QrError('token_units');
  final digits = units.toString().padLeft(decimals + 1, '0');
  if (decimals == 0) return digits;
  final whole = digits.substring(0, digits.length - decimals);
  final frac = digits.substring(digits.length - decimals).replaceFirst(RegExp(r'0+$'), '');
  return frac.isEmpty ? whole : '$whole.$frac';
}

/// Typed text as base units with the token's decimals, or null when it is not a whole number of
/// base units (more decimal places than the token has, or anything but digits and one point).
BigInt? qrTokenUnitsParse(String text, int decimals) {
  final t = text.trim();
  final m = RegExp(r'^([0-9]+)(?:\.([0-9]*))?$').firstMatch(t);
  if (m == null || decimals < 0 || decimals > kQrTokenDecimalsMax) return null;
  final frac = (m.group(2) ?? '').replaceFirst(RegExp(r'0+$'), '');
  if (frac.length > decimals) return null;
  return BigInt.parse(m.group(1)! + frac.padRight(decimals, '0'));
}

// ---- The vortice key, QUILL form.

const String kQrVortHrp = 'vort';
const int kQrVortVersion = 1;

/// A vortice this wallet ships, and the hash of its code as shipped.
class QrShippedVortice {
  const QrShippedVortice({required this.program, required this.name, required this.codeHash, required this.mintsShe});
  final String program;
  final String name;
  final String codeHash;

  /// Only The Reserve extra-mints; no addable vortice mints SHE.
  final bool mintsShe;
}

const List<QrShippedVortice> kQrShippedVortices = [
  QrShippedVortice(program: kQrLaunchpadProgram, name: 'Token launchpad', codeHash: kQrLaunchpadCodeHash, mintsShe: false),
];

final RegExp _programId = RegExp(r'^[a-z0-9][a-z0-9.-]{2,63}$');

String qrVorticeKeyEncode(String program, Uint8List codeHash) {
  if (!_programId.hasMatch(program)) throw QrError('vortice_program');
  final id = ascii.encode(program);
  return qrBech32mEncode(kQrVortHrp, Uint8List.fromList([kQrVortVersion, id.length, ...id, ...qrNeed48(codeHash, 'vortice_hash')]));
}

/// The program id and code hash a QUILL vortice key names; refused as `vortice_key_` and what (its
/// case, prefix, characters, checksum or padding), vortice_key_version or vortice_key_shape, and
/// the v12 key (`vort1.` with an origin) as vortice_old.
({String program, Uint8List codeHash}) qrVorticeKeyDecode(String text) {
  // The v12 form names an origin to download the code from: never on the new chain.
  if (text.trim().startsWith('vort1.')) throw QrError('vortice_old');
  final data = qrBech32mDecode(kQrVortHrp, text, 'vortice_key');
  if (data.isEmpty || data[0] != kQrVortVersion) throw QrError('vortice_key_version');
  if (data.length < 2 || data.length != 2 + data[1] + 48) throw QrError('vortice_key_shape');
  final program = String.fromCharCodes(data.sublist(2, 2 + data[1]));
  if (!_programId.hasMatch(program)) throw QrError('vortice_key_shape');
  return (program: program, codeHash: Uint8List.fromList(data.sublist(2 + data[1])));
}

/// The shipped vortice a key adds: refused as vortice_unknown when this wallet ships no such
/// program, and vortice_code when the key's hash is not the hash of the code this wallet holds.
QrShippedVortice qrVorticeAdmit(String text, {List<QrShippedVortice> shipped = kQrShippedVortices}) {
  final k = qrVorticeKeyDecode(text);
  for (final v in shipped) {
    if (v.program != k.program) continue;
    if (qrHexOf(k.codeHash) != v.codeHash) throw QrError('vortice_code');
    if (v.mintsShe) throw QrError('vortice_mint');
    return v;
  }
  throw QrError('vortice_unknown');
}

/// Whether a vortice kept in the wallet file is still the code this wallet ships: after an
/// update that changed the code the tab is not shown until its new key is entered.
bool qrVorticeStillShipped(String program, String? codeHash, {List<QrShippedVortice> shipped = kQrShippedVortices}) =>
    shipped.any((v) => v.program == program && v.codeHash == codeHash && !v.mintsShe);

/// The hash of a vortice's code: H(vortCode, id length || id || each file in the order given:
/// u16le path length || path || u32le length || content, CRLF read as LF).
Uint8List qrVorticeCodeHash(String program, List<(String, Uint8List)> files) {
  final out = BytesBuilder();
  final id = ascii.encode(program);
  out.addByte(id.length);
  out.add(id);
  for (final (path, raw) in files) {
    final p = utf8.encode(path);
    final content = _lf(raw);
    out.add(Uint8List(2)..buffer.asByteData().setUint16(0, p.length, Endian.little));
    out.add(p);
    out.add(Uint8List(4)..buffer.asByteData().setUint32(0, content.length, Endian.little));
    out.add(content);
  }
  return qrH('vortCode', [out.toBytes()]);
}

Uint8List _lf(Uint8List raw) {
  final out = BytesBuilder();
  for (var i = 0; i < raw.length; i++) {
    if (raw[i] == 13 && i + 1 < raw.length && raw[i + 1] == 10) continue;
    out.addByte(raw[i]);
  }
  return out.toBytes();
}

/// What the tab says for a refusal, in plain words.
String qrLaunchpadFaultLine(String reason) {
  switch (reason) {
    case 'phrase_words':
      return 'A creator phrase is 24 words.';
    case 'phrase_word':
      return 'One of those words is not on the creator word list. Check each word.';
    case 'phrase_checksum':
      return 'Those words do not make a creator phrase. Check each word and its order.';
    case 'token_name':
      return 'A name is 3 to 12 capital letters, digits or hyphens, with no hyphen first or last.';
    case 'token_name_reserved':
      return 'SHE and RHO are never a token\'s name.';
    case 'token_name_taken':
      return 'That name is taken. A name is created once on the whole chain.';
    case 'token_decimals':
      return 'Decimal places are 0 to 18.';
    case 'token_max':
      return 'The maximum supply is at least 1 base unit and at most 9223372036854775807 base units.';
    case 'token_amount':
      return 'Enter an amount above zero.';
    case 'token_supply':
      return 'That would take the issued total past the maximum supply.';
    case 'token_auth':
      return 'This creator phrase did not create that token.';
    case 'token_unknown':
      return 'The chain holds no such token.';
    case 'asset':
      return 'A vortice never makes SHE.';
    case 'vortice_code':
      return 'That key is for other code than this wallet holds. The tab is not added.';
    case 'vortice_unknown':
      return 'This wallet does not ship the vortice that key names.';
    case 'vortice_old':
      return 'That key is of the old form, which downloads its code. This wallet downloads no vortice.';
    case 'vortice_mint':
      return 'A vortice that would make SHE is never added.';
  }
  if (reason.startsWith('vortice_key')) return 'That is not a vortice key.';
  return 'It could not be checked ($reason). Nothing was sent.';
}
