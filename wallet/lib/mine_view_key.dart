import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'shear_ed25519.dart';
import 'shear_ledger.dart';

/// N5 (owner card, 21 Nov): the stats key ShearK-Miner takes from a key file
/// (--view-key-file, mode 0600) or SHEAR_VIEW_KEY, never its command line.
///
/// The pool gives a miner the key to its own stats page only when the login
/// proves the payout dest. The wallet derives a view key per mining dest,
///   view seed = SHA256("shear-mine-view-v1" || spendSeed || dest20),
/// and the dest's owner key (the one-time key the dest20 hashes) signs a
/// delegation of it for this book:
///   delegation = ownerPub || viewPub || sig                     (128 bytes)
///   sig over "shear-mine-view-deleg-v1" || lp(book) || dest20 || viewPub.
/// The stats key is hex(delegation || view seed), 320 characters. ShearK signs
/// the pool's login challenge with the view seed:
///   "shear-mine-view-login-v1" || lp(book) || lp(pool fee dest) || lp(tag) || challenge(32).
/// lp(s) is u32le(byte length) || s. The view seed opens the stats page and
/// nothing else: it is not the spend seed or the one-time key, and it signs
/// no spend, certificate or delegation. pool/src/mine_view_login.js checks
/// the same bytes.
const String kMineViewDomain = 'shear-mine-view-v1';
const String kMineViewDelegDomain = 'shear-mine-view-deleg-v1';
const String kMineViewLoginDomain = 'shear-mine-view-login-v1';
const int kMineViewDelegBytes = 128;
const int kMineViewKeyBytes = 160;

/// Under the stats-key button: what it is and what it cannot do.
const String kMineViewKeyLine =
    'Copy stats key copies the stats key for ShearK. Save it to a file only you can read '
    '(chmod 600) and start ShearK with --view-key-file <file>, or set SHEAR_VIEW_KEY. '
    'It opens your own miner page at the pool and cannot spend. Keep it private.';

Uint8List _lp(String s) {
  final b = utf8.encode(s);
  final n = b.length;
  return Uint8List.fromList([n & 0xff, (n >> 8) & 0xff, (n >> 16) & 0xff, (n >> 24) & 0xff, ...b]);
}

bool _same(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

String _hex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

/// The view seed of one mining dest.
Uint8List? mineViewSeed(Uint8List spendSeed, Uint8List dest20) {
  if (spendSeed.length != 32 || dest20.length != 20) return null;
  return Uint8List.fromList(sha256.convert([...utf8.encode(kMineViewDomain), ...spendSeed, ...dest20]).bytes);
}

Uint8List? mineViewDelegationMessage(String book, Uint8List dest20, Uint8List viewPub) {
  if (book.isEmpty || dest20.length != 20 || viewPub.length != 32) return null;
  return Uint8List.fromList([...utf8.encode(kMineViewDelegDomain), ..._lp(book), ...dest20, ...viewPub]);
}

Uint8List? mineViewLoginMessage(String book, String feeDest, String tag, Uint8List challenge) {
  if (book.isEmpty || tag.isEmpty || challenge.length != 32) return null;
  return Uint8List.fromList([
    ...utf8.encode(kMineViewLoginDomain),
    ..._lp(book),
    ..._lp(feeDest),
    ..._lp(tag),
    ...challenge,
  ]);
}

/// The dest20 and view pub a delegation names for book [name], or null.
({Uint8List ownerPub, Uint8List dest20, Uint8List viewPub})? verifyMineViewDelegation(Uint8List entry, String name) {
  if (entry.length != kMineViewDelegBytes || name.isEmpty) return null;
  final ownerPub = Uint8List.fromList(entry.sublist(0, 32));
  final viewPub = Uint8List.fromList(entry.sublist(32, 64));
  final sig = Uint8List.fromList(entry.sublist(64, 128));
  final dest20 = destCommitFromSpendPub(ownerPub);
  final message = mineViewDelegationMessage(name, dest20, viewPub);
  if (message == null || !ed25519Verify(ownerPub, message, sig)) return null;
  return (ownerPub: ownerPub, dest20: dest20, viewPub: viewPub);
}

/// delegation || view seed (160 bytes) for the one-time dest of
/// ([spendSeed], [shared]) on book [name]. Null when an input is not usable
/// or the result does not verify.
Uint8List? mineViewKey({required Uint8List spendSeed, required Uint8List shared, required String name}) {
  if (spendSeed.length != 32 || shared.length != 32 || name.isEmpty) return null;
  try {
    final ownerPub = stealthTweakPub(ed25519PublicFromSeed(spendSeed), shared);
    final dest20 = destCommitFromSpendPub(ownerPub);
    final seed = mineViewSeed(spendSeed, dest20);
    if (seed == null) return null;
    final viewPub = ed25519PublicFromSeed(seed);
    final message = mineViewDelegationMessage(name, dest20, viewPub);
    if (message == null) return null;
    final sig = stealthSign(spendSeed, shared, message);
    final deleg = Uint8List.fromList([...ownerPub, ...viewPub, ...sig]);
    final got = verifyMineViewDelegation(deleg, name);
    if (got == null || !_same(got.dest20, dest20)) return null;
    return Uint8List.fromList([...deleg, ...seed]);
  } catch (_) {
    return null;
  }
}

/// The view key's answer to a pool's login challenge (what ShearK sends).
Uint8List? signMineViewLogin(Uint8List viewSeed, String book, String feeDest, String tag, Uint8List challenge) {
  if (viewSeed.length != 32) return null;
  final message = mineViewLoginMessage(book, feeDest, tag, challenge);
  return message == null ? null : ed25519Sign(viewSeed, message);
}

bool verifyMineViewLogin(Uint8List viewPub, Uint8List sig, String book, String feeDest, String tag, Uint8List challenge) {
  final message = mineViewLoginMessage(book, feeDest, tag, challenge);
  return message != null && ed25519Verify(viewPub, message, sig);
}

/// The stats key (320 hex) of the wallet's mining dest for book [name];
/// '' when the wallet has no spend seed or view key. The dest is the one
/// [ShearLedger.miningDest] shows.
String miningViewKeyHex(ShearLedger ledger, String name, String restFrame, {String? paymentCode}) {
  final key = ledger.miningViewKey(name, restFrame, paymentCode: paymentCode);
  return key == null ? '' : _hex(key);
}

/// The wallet's own answer ("My miner stats" and the CLI miner-stats /
/// revoke-links commands), apart from ShearK's login answer by its domain
/// and an action word:
///   "shear-mine-view-wallet-v1" || lp(action) || lp(book) || lp(pool fee dest) || lp(tag) || lp(pool host)? || challenge(32)
/// "session" opens a 15-minute stats session at the pool; "revoke" drops
/// every printed link of the tag. pool/src/mine_view_login.js checks the
/// same bytes (verifyViewWallet).
const String kMineViewWalletDomain = 'shear-mine-view-wallet-v1';
const String kMineViewActionSession = 'session';
const String kMineViewActionRevoke = 'revoke';

/// The pool host a wallet answer is signed for (C-820 item 5). Empty when
/// [poolBase] is not an http(s) URL. The rule is the pool's
/// (pool/src/mine_view_login.js mineViewPoolHost, over its configured public
/// host): the host in lowercase, an IPv6 host in brackets, then ":port" only
/// when the URL names a port that is not its scheme's default. The pool
/// checks the answer against its configured host, never the Host header.
String mineViewOrigin(String poolBase) {
  final uri = Uri.tryParse(poolBase.trim());
  if (uri == null || uri.host.isEmpty) return '';
  if (uri.scheme != 'http' && uri.scheme != 'https') return '';
  final name = uri.host.toLowerCase();
  final host = name.contains(':') ? '[$name]' : name;
  if (!uri.hasPort) return host;
  return '$host:${uri.port}';
}

Uint8List? mineViewWalletMessage(
  String action,
  String book,
  String feeDest,
  String tag,
  Uint8List challenge, {
  String origin = '',
}) {
  if (action != kMineViewActionSession && action != kMineViewActionRevoke) return null;
  if (book.isEmpty || tag.isEmpty || challenge.length != 32) return null;
  final bytes = <int>[
    ...utf8.encode(kMineViewWalletDomain),
    ..._lp(action),
    ..._lp(book),
    ..._lp(feeDest),
    ..._lp(tag),
  ];
  if (origin.isNotEmpty) bytes.addAll(_lp(origin));
  bytes.addAll(challenge);
  return Uint8List.fromList(bytes);
}

/// The view key's wallet answer for [action].
Uint8List? signMineViewWallet(
    Uint8List viewSeed, String action, String book, String feeDest, String tag, Uint8List challenge,
    {String origin = ''}) {
  if (viewSeed.length != 32) return null;
  final message = mineViewWalletMessage(action, book, feeDest, tag, challenge, origin: origin);
  return message == null ? null : ed25519Sign(viewSeed, message);
}

bool verifyMineViewWallet(
    Uint8List viewPub, Uint8List sig, String action, String book, String feeDest, String tag, Uint8List challenge,
    {String origin = ''}) {
  final message = mineViewWalletMessage(action, book, feeDest, tag, challenge, origin: origin);
  return message != null && ed25519Verify(viewPub, message, sig);
}

/// The pool's public tag of a miner login dest (pool.js publicMinerTag):
/// "m" + the first 8 hex of SHA256("shear-miner-tag-v1" || dest).
String minerTagOfDest(String dest) {
  final d = dest.trim().split('.').first;
  final h = sha256.convert([...utf8.encode('shear-miner-tag-v1'), ...utf8.encode(d)]).toString();
  return 'm${h.substring(0, 8)}';
}
