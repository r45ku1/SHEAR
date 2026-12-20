// R01c test harness: what R01c's sync rules require of a test book.
//
// R01c (docs/R01c-DESIGN.md) reads Spendable and history from the verified
// body scan only: the planner plans nothing, and the Spendable figure is not
// painted, until the scan cursor has reached the verified tip. A test book
// that settles a tip by hand (settleTo, noteNodeCheckedTip, a restored
// session) stands for a wallet whose scan has reached that tip. These
// helpers move the cursor there. They never move it past the tip and never
// mark a note proven; [pinTestBook] says which notes a test marks.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_body_scan.dart' show merkleRootOfLeaves, wireTxLeaf;
import 'package:shear_wallet/shear_hash.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_checkpoint.dart';
import 'package:shear_wallet/shear_session.dart';

import 'spend_chain.dart';
import 'verified_chain.dart';

extension ScannedBook on ShearLedger {
  /// The body scan has reached the verified tip [bookTip].
  void scanToTip() {
    restoreBodyScan(
      required: false,
      scanTo: bookTip,
      leaves: const <String, List<String>>{},
    );
    // W6: a scan that reached the tip is a successful read in this process.
    markSpendableReadForTest();
  }

  /// [plannerSelectableNanos] on a book whose scan has reached its tip.
  BigInt plannerAtTip(String restFrame, {String? paymentCode}) {
    scanToTip();
    return plannerSelectableNanos(restFrame, paymentCode: paymentCode);
  }
}

extension AnsweredRemoteWarning on ShearSession {
  /// The user chose the public node and answered R01c's remote-node warning
  /// (design 5.7: the warning is its own answer, not the old consent).
  void answerPublicNode() {
    publicNodeChoiceMade = true;
    publicNodeConsent = true;
    remoteWarningAck = true;
  }
}

/// Lets the saves a test's wallet has asked for land. A widget test that
/// unlocks a wallet ends with the follow's own save still in flight; it calls
/// this (in runAsync) before it removes the wallet folder, so the save never
/// lands in a folder that is being deleted.
Future<void> sessionSavesLanded(ShearSession session) async {
  while (!ShearSession.debugPersistIdle(session.store)) {
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
}

/// The checkpoint pin a pinned test book verifies against: the real
/// ShearHash-v3 header [VerifiedChain] mines at the 4-bit ASERT floor (the
/// stand-in work the wallet's own verifier accepts, no consensus change),
/// naming [testGenesisHash] as the chain's height-1 block so spends sign for
/// the test chain the fakes serve. Built once per test process.
CheckpointPin testBookPin() {
  final have = _testBookPin;
  if (have != null) return have;
  final vp = VerifiedChain(pinHeight: kTestBookPinHeight).pin;
  return _testBookPin = CheckpointPin(
    network: vp.network,
    height: vp.height,
    hashHex: vp.hashHex,
    timeMs: vp.timeMs,
    bits: vp.bits,
    anchorHeight: vp.anchorHeight,
    anchorTimeMs: vp.anchorTimeMs,
    anchorBits: vp.anchorBits,
    priorTimesMs: vp.priorTimesMs,
    genesisHashHex: testGenesisHashHex(),
  );
}

CheckpointPin? _testBookPin;

/// Height of [testBookPin].
const int kTestBookPinHeight = 11;

extension PinnedBook on ShearLedger {
  /// R01c refuses to sync a production book with no checkpoint (no pin-less
  /// walk outside regtest). Install [testBookPin] and put the scan cursor at
  /// the pin: the bodies at and below it are the ones an earlier scan proved,
  /// so the notes the test holds there carry `bodyProven`.
  void pinTestBook() {
    installCheckpoint(testBookPin());
    restoreBodyScan(
      required: false,
      scanTo: kTestBookPinHeight,
      leaves: const <String, List<String>>{},
    );
  }
}

// ---------------------------------------------------------------------------
// A body-carrying test chain (R01c design 5.6, 5.8).
//
// R01c reads a wallet only from block bodies that give the merkle root of a
// header the wallet verified itself. [BodyChain] is that chain for a test:
// real ShearHash-v3 headers above [testBookPin], mined at the 4-bit ASERT
// floor (the stand-in work the wallet's own verifier accepts, the same scheme
// as [VerifiedChain]), each one committing to the merkle root of its body.
// The root is the wallet's own [merkleRootOfLeaves] over [wireTxLeaf] of each
// row, so a body passes the wallet's proof exactly when it is the body the
// header commits to. Nothing here is a balance or a note list: a test puts
// the rows a node would hold (its sealed vouts, the spends it posted with
// their spend tags) into blocks, and the wallet finds what is its own.
// ---------------------------------------------------------------------------

const int _bodyChainFloorBits = 4 * 65536;
const int _bodyChainAnchorMs = 1599904780000;

/// Header time at [height] on a [BodyChain]: the [VerifiedChain] schedule,
/// 26 h behind, so the ASERT quote is the 4-bit floor at every height.
int bodyChainTimeAt(int height) => _bodyChainAnchorMs + (height - 1) * 90000 + 93600000;

String _bcHex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

// The fixture's own ShearHash-v3 work, kept for the test process. The wallet
// hashes in light mode only (about 0.1 to 0.2 s a hash on a test host), and a
// header at the 4-bit floor takes 16 tries on average, so a chain a file
// builds again (the same pin, bodies and salts: every empty chain to the same
// tip) was mined again in each case. These hold only the fixture's results;
// the wallet under test still hashes and checks every header it reads.
//
// [_bcNonceMemo]: the nonce that meets the floor, by the unmined header (its
// nonce bytes zero). [_bcHashMemo]: the digest of a header the fixture has
// hashed, by its bytes (the parent link of the next header).
final Map<String, int> _bcNonceMemo = {};
final Map<String, Uint8List> _bcHashMemo = {};

Uint8List _bcHashOf(Uint8List header) {
  final key = _bcHex(header);
  final have = _bcHashMemo[key];
  if (have != null) return have;
  return _bcHashMemo[key] = shearHashV3(Uint8List.fromList(header))!;
}

Uint8List _bcBytes(String hex) => Uint8List.fromList([
      for (var i = 0; i + 1 < hex.length; i += 2) int.parse(hex.substring(i, i + 2), radix: 16),
    ]);

String _bcCore(int height, int i, int salt) =>
    _bcHex(sha256.convert(utf8.encode('shear-test-core:$height:$i:$salt')).bytes);

Uint8List _bcRoot(List<Map<String, dynamic>> rows, int height, int salt) => merkleRootOfLeaves([
      for (var i = 0; i < rows.length; i++) wireTxLeaf(rows[i], _bcBytes(_bcCore(height, i, salt))),
    ]);

/// An unmined header at [height]: version 1, the parent link, the body root,
/// the salt byte, the schedule time and the 4-bit floor bits.
Uint8List _bcHeader({required Uint8List prev, required Uint8List root, required int height, required int salt}) {
  final h = Uint8List(128);
  h[0] = 1;
  h.setRange(4, 36, prev);
  h.setRange(36, 68, root);
  h[80] = salt & 0xff;
  var ts = bodyChainTimeAt(height);
  for (var i = 0; i < 8; i++) {
    h[100 + i] = ts & 0xff;
    ts >>= 8;
  }
  var b = _bodyChainFloorBits;
  for (var i = 0; i < 4; i++) {
    h[108 + i] = b & 0xff;
    b >>= 8;
  }
  return h;
}

/// A row as a node's `/block?wire=1` sends it: every byte field as
/// `{"$hex": ...}`, then through JSON, so nothing reaches the wallet that a
/// wire could not carry.
Object? wireRow(Object? v) {
  Object? conv(Object? x) {
    if (x is Uint8List) return <String, String>{r'$hex': _bcHex(x)};
    if (x is BigInt) return x.toString();
    if (x is Map) return <String, dynamic>{for (final e in x.entries) e.key.toString(): conv(e.value)};
    if (x is List) return [for (final y in x) conv(y)];
    return x;
  }

  return jsonDecode(jsonEncode(conv(v)));
}

const _txByteKeys = {
  'prev', 'commit', 'noteCommit', 'rEph', 'rCt', 'amtCt', 'admitPub', 'viewTag',
  'excess', 'c0', 'spendTag',
};

Object? _reviveField(Object? v) {
  if (v is String && v.length.isEven && RegExp(r'^[0-9a-fA-F]+$').hasMatch(v)) return _bcBytes(v.toLowerCase());
  return v;
}

Object? _reviveDest20(Object? v) {
  if (v is Map && v.length == 1 && v[r'$hex'] is String) return _bcBytes(v[r'$hex'] as String);
  return v;
}

Map<String, dynamic> _reviveRow(Object? o) {
  final row = Map<String, dynamic>.from(o as Map);
  for (final k in _txByteKeys) {
    if (row[k] != null && row[k] is! List) row[k] = _reviveField(row[k]);
  }
  if (row['dest20'] != null) row['dest20'] = _reviveDest20(row['dest20']);
  if (row['r'] != null && row['r'] is! List) row['r'] = _reviveField(row['r']);
  if (row['rangeProof'] is String) row['rangeProof'] = _reviveField(row['rangeProof']);
  return row;
}

/// A body the wallet posted, as the node holds it (crypto/note.js reviveTx:
/// HTTP JSON posts byte fields as hex, the node keeps them as bytes, and its
/// `/block?wire=1` sends them back as `{"$hex"}`).
Map<String, dynamic> nodeHeldRow(Map<String, dynamic> posted) {
  final out = Map<String, dynamic>.from(posted);
  if (out['vin'] is List) out['vin'] = [for (final r in out['vin'] as List) r is Map ? _reviveRow(r) : r];
  if (out['vout'] is List) out['vout'] = [for (final r in out['vout'] as List) r is Map ? _reviveRow(r) : r];
  final ap = out['admit_proof'];
  if (ap is Map) {
    final p = Map<String, dynamic>.from(ap);
    if (p['c0'] != null) p['c0'] = _reviveField(p['c0']);
    if (p['spendTag'] != null) p['spendTag'] = _reviveField(p['spendTag']);
    if (p['r'] is List) p['r'] = [for (final x in p['r'] as List) _reviveField(x)];
    out['admit_proof'] = p;
    out['spendTag'] ??= p['spendTag'];
  }
  if (out['spendTag'] != null && out['spendTag'] is! Uint8List) out['spendTag'] = _reviveField(out['spendTag']);
  if (out['excess'] != null) out['excess'] = _reviveField(out['excess']);
  if (out['dest20'] != null) out['dest20'] = _reviveDest20(out['dest20']);
  return out;
}

class BodyChain {
  /// [serveGenesis]: the host also serves header 1, the genesis header the
  /// pin names ([testGenesisHeader] hashes to [testBookPin]'s genesis), as a
  /// node's `/header?height=1` and `/headers?from=1&to=1` do. Off by default:
  /// a book that binds a served genesis drops rows it held before.
  BodyChain({CheckpointPin? pin, int? tip, this.serveGenesis = false, List<String> nonceLines = const []})
      : pin = pin ?? testBookPin() {
    if (serveGenesis) {
      expect(this.pin.genesisHashHex, testGenesisHashHex(), reason: 'header 1 is the one the pin names');
      _low[1] = testGenesisHeader();
    }
    this.tip = tip ?? this.pin.height;
    if (nonceLines.isNotEmpty) loadNonceLines(nonceLines);
    mineServed();
  }

  BodyChain._fromLow(this.pin, this.tip, Map<int, Uint8List> low, Map<int, List<Map<String, dynamic>>> rows)
      : serveGenesis = true {
    _bodiesBelow = true;
    _low.addAll(low);
    _rows.addAll(rows);
    mineServed();
  }

  /// A chain from its own genesis (R01c design 5.8, "Blocks at and below the
  /// pin: their headers are proven by hash links down from the pin's own
  /// hash"): headers 1..[pinHeight] each link to the ShearHash-v3 of the one
  /// below and commit to the merkle root of their body ([below] holds the
  /// rows by height); the pin is the hash of header [pinHeight], as a release
  /// checkpoint is. Those headers carry no work (the wallet checks only
  /// their links). Above the pin the chain is mined as any [BodyChain] is.
  factory BodyChain.fromGenesis({
    required int pinHeight,
    required int tip,
    Map<int, List<Map>> below = const {},
  }) {
    expect(pinHeight, greaterThanOrEqualTo(11), reason: 'a pin names the ten header times below it');
    final rows = <int, List<Map<String, dynamic>>>{};
    for (final e in below.entries) {
      expect(e.key, inInclusiveRange(1, pinHeight), reason: 'rows above the pin go in with addRow');
      rows[e.key] = [for (final r in e.value) Map<String, dynamic>.from(wireRow(r) as Map)];
    }
    final low = <int, Uint8List>{};
    var prev = Uint8List(32);
    for (var h = 1; h <= pinHeight; h++) {
      final header = _bcHeader(prev: prev, root: _bcRoot(rows[h] ?? const [], h, 0), height: h, salt: 0);
      low[h] = header;
      prev = _bcHashOf(header);
    }
    final pin = CheckpointPin(
      network: 'testnet-v12-fixture',
      height: pinHeight,
      hashHex: _bcHex(prev),
      timeMs: bodyChainTimeAt(pinHeight),
      bits: _bodyChainFloorBits,
      anchorHeight: kConsensusAnchorHeight,
      anchorTimeMs: _bodyChainAnchorMs,
      anchorBits: kConsensusAnchorBits,
      priorTimesMs: [for (var i = 10; i >= 1; i--) bodyChainTimeAt(pinHeight - i)],
    );
    expect(checkpointPinWellFormed(pin), isTrue);
    return BodyChain._fromLow(pin, tip, low, rows);
  }

  /// The host serves header 1 (and, for [BodyChain.fromGenesis], every
  /// header and body at and below the pin).
  final bool serveGenesis;

  /// Headers at and below the pin this host serves.
  final Map<int, Uint8List> _low = {};

  /// A [BodyChain.fromGenesis] host: it serves the bodies below the pin too.
  bool _bodiesBelow = false;

  /// The host has the header at [height].
  bool serves(int height) => (height > pinHeight && height <= tip) || _low.containsKey(height);

  /// Mines every served header now, so a read never waits on mining (a
  /// wallet read has its own timeout).
  void mineServed() {
    if (tip > pinHeight) headerAt(tip);
  }

  /// The checkpoint the chain builds on. Its block and everything below it
  /// are what an earlier scan proved.
  final CheckpointPin pin;

  /// The tip `/stats` serves.
  late int tip;

  /// Heights the host reports as reorged (`/stats` `orphans`), when set.
  List<int>? orphans;

  final Map<int, List<Map<String, dynamic>>> _rows = {};
  final Map<int, Uint8List> _headers = {};
  final List<({int from, int salt})> _branches = [(from: 0, salt: 0)];

  int get pinHeight => pin.height;

  /// Puts [row] (a body the wallet posted, a sealed vout's transaction) in
  /// the block at [height], above the pin. Headers from there up are mined
  /// again over the new root; the served tip covers [height].
  void addRow(int height, Map row) {
    expect(height, greaterThan(pinHeight), reason: 'bodies at and below the pin were proven earlier');
    _rows.putIfAbsent(height, () => []).add(Map<String, dynamic>.from(wireRow(row) as Map));
    _headers.removeWhere((h, _) => h >= height);
    if (height > tip) tip = height;
    mineServed();
  }

  /// A spend the wallet posted (its body as the node received it), mined
  /// into the block at [height].
  void mineSpend(int height, Map<String, dynamic> postedBody) => addRow(height, nodeHeldRow(postedBody));

  /// Nonces for empty headers above the pin. Each line is
  /// `height nonce digest`. A cached header is not hashed again here.
  /// The wallet still hashes every header it accepts. The served tip
  /// stays where the caller left it.
  int loadNonceLines(List<String> lines) {
    var prev = _bcBytes(pin.hashHex);
    var loaded = 0;
    for (final line in lines) {
      final parts = line.trim().split(' ');
      if (parts.length != 3) continue;
      final height = int.parse(parts[0]);
      final nonce = int.parse(parts[1]);
      final digest = _bcBytes(parts[2]);
      final raw = _bcHeader(prev: prev, root: rootAt(height), height: height, salt: _saltAt(height));
      final unmined = _bcHex(raw);
      shearSetNonce(raw, nonce);
      _bcNonceMemo[unmined] = nonce;
      _bcHashMemo[_bcHex(raw)] = digest;
      _headers[height] = Uint8List.fromList(raw);
      prev = digest;
      loaded += 1;
    }
    return loaded;
  }

  /// The served tip grows to [height] with empty blocks.
  void extendTo(int height) {
    if (height > tip) tip = height;
    mineServed();
  }

  /// A reorg: the blocks from [from] up are replaced by another branch (its
  /// headers differ in their salt byte) with empty bodies, served to
  /// [newTip]. The new branch must be longer to carry more work.
  void reorgFrom(int from, {required int newTip}) {
    expect(from, greaterThan(pinHeight), reason: 'the pin never moves');
    _rows.removeWhere((h, _) => h >= from);
    _headers.removeWhere((h, _) => h >= from);
    _branches.add((from: from, salt: _branches.length));
    tip = newTip;
    mineServed();
  }

  int _saltAt(int height) {
    var salt = 0;
    for (final b in _branches) {
      if (b.from <= height) salt = b.salt;
    }
    return salt;
  }

  List<Map<String, dynamic>> rowsAt(int height) => List.unmodifiable(_rows[height] ?? const []);

  /// The leaf core a node serves for row [i] of block [height] (any fixed
  /// 32 bytes: the leaf binds the row's canonical body through it).
  String coreAt(int height, int i) => _bcCore(height, i, _saltAt(height));

  Uint8List rootAt(int height) => _bcRoot(_rows[height] ?? const <Map<String, dynamic>>[], height, _saltAt(height));

  /// The real header at [height]: mined above the pin, linked to the one
  /// below; at or below the pin, the hash-linked header this host serves.
  Uint8List headerAt(int height) {
    final low = _low[height];
    if (low != null) return low;
    expect(height, greaterThan(pinHeight));
    final have = _headers[height];
    if (have != null) return have;
    final prev = height - 1 == pinHeight ? _bcBytes(pin.hashHex) : _bcHashOf(headerAt(height - 1));
    final h = _bcHeader(prev: prev, root: rootAt(height), height: height, salt: _saltAt(height));
    final unmined = _bcHex(h);
    final known = _bcNonceMemo[unmined];
    if (known != null) {
      shearSetNonce(h, known);
      return _headers[height] = Uint8List.fromList(h);
    }
    for (var n = 0; n < 1 << 16; n++) {
      shearSetNonce(h, n);
      final mined = Uint8List.fromList(h);
      final digest = shearHashV3(mined);
      if (digest != null && shearMeetsTarget(digest, _bodyChainFloorBits)) {
        _bcNonceMemo[unmined] = n;
        _bcHashMemo[_bcHex(mined)] = digest;
        return _headers[height] = mined;
      }
    }
    fail('no ShearHash-v3 nonce meets the 4-bit floor');
  }

  String hexAt(int height) => _bcHex(headerAt(height));

  /// The spent-set cursor a node at this tip names: "<height>.<block hash>"
  /// (node/src/rpc.js).
  String tipCursor() => '$tip.${_bcHex(_bcHashOf(headerAt(tip)))}';

  /// `GET /stats`: the host tip and its header.
  Map<String, dynamic> statsJson() => <String, dynamic>{
        'height': tip,
        if (tip > pinHeight) 'header': hexAt(tip),
        if (orphans != null) 'orphans': orphans,
      };

  /// `GET /header?height=`; a height the host does not have is a miss.
  Map<String, dynamic> headerJson(int height) {
    if (!serves(height)) throw StateError('no header at $height');
    return <String, dynamic>{'height': height, 'header': hexAt(height)};
  }

  /// `GET /block?height=&wire=1`: the rows and their leaf cores. At and
  /// below the pin only a [BodyChain.fromGenesis] host has the bodies.
  Map<String, dynamic> blockJson(int height) {
    final below = _bodiesBelow && _low.containsKey(height);
    if (!below && (height <= pinHeight || height > tip)) throw StateError('no block at $height');
    headerAt(height);
    final rows = _rows[height] ?? const <Map<String, dynamic>>[];
    return <String, dynamic>{
      'height': height,
      'txs': [for (final r in rows) jsonDecode(jsonEncode(r))],
      'txCores': [for (var i = 0; i < rows.length; i++) coreAt(height, i)],
    };
  }

  /// The header fetch a test hands the ledger directly.
  Future<List<({int height, Uint8List header})>> fetch(int from, int to) async => [
        for (var h = from <= pinHeight ? pinHeight + 1 : from; h <= to && h <= tip; h++) (height: h, header: headerAt(h)),
      ];

  /// The ledger reads header times against this chain's clock.
  void bindClock(ShearLedger ledger) => ledger.bindHeaderClock(bodyChainTimeAt(tip));
}

/// A node double that serves a [BodyChain]: `/stats`, `/header` and
/// `/block?wire=1` come from it once [bodyChain] is set (until then the
/// double answers as before). [beforeFirstRead] runs at R01c's first read of
/// a sync (`/stats`): a hold or gate that sat on a removed route sits here.
mixin ServesBodyChain on ShearPoolClient {
  BodyChain? bodyChain;
  Future<void> Function()? beforeFirstRead;
  int chainStatsReads = 0;
  final List<int> bodyReads = [];

  @override
  Future<Map<String, dynamic>> stats() async {
    final chain = bodyChain;
    if (chain == null) return super.stats();
    chainStatsReads += 1;
    final gate = beforeFirstRead;
    if (gate != null) await gate();
    return chain.statsJson();
  }

  @override
  Future<Map<String, dynamic>> headerAt(int height, {Duration timeout = const Duration(seconds: 5)}) async {
    final chain = bodyChain;
    if (chain == null) return super.headerAt(height, timeout: timeout);
    return chain.headerJson(height);
  }

  @override
  Future<Map<String, dynamic>> wireBlock(int height, {Duration timeout = const Duration(seconds: 8)}) async {
    final chain = bodyChain;
    if (chain == null) return super.wireBlock(height, timeout: timeout);
    bodyReads.add(height);
    return chain.blockJson(height);
  }
}

/// A loopback test server's answer to R01c's chain reads from [chain]:
/// `/stats` (with [extraStats] on top, such as a host reorg list),
/// `/header?height=`, `/headers?from=&to=` and `/block?height=&wire=1`. Returns false for any other
/// route. [failBodies] answers every body read 500, as a node that fails the
/// read of this wallet's bodies.
Future<bool> answerChainRead(
  BodyChain chain,
  HttpRequest req, {
  Map<String, dynamic> extraStats = const {},
  bool failBodies = false,
}) async {
  final path = req.uri.path;
  final height = int.tryParse(req.uri.queryParameters['height'] ?? '');
  Object? body;
  var status = 200;
  if (path == '/stats' || path == '/api/stats') {
    body = <String, dynamic>{'ok': true, ...chain.statsJson(), ...extraStats};
  } else if (path == '/header' || path == '/api/explorer/header') {
    try {
      body = chain.headerJson(height ?? -1);
    } on StateError {
      status = 404;
      body = {'ok': false};
    }
  } else if (path == '/headers' || path == '/api/explorer/headers') {
    // The batch form of the header read: the served headers in [from, to]
    // (above the pin, and below it only what the host serves there: the ones
    // at and below it were proven by an earlier scan).
    final from = int.tryParse(req.uri.queryParameters['from'] ?? '') ?? 1;
    final to = int.tryParse(req.uri.queryParameters['to'] ?? '') ?? from;
    body = <String, dynamic>{
      'ok': true,
      'from': from,
      'to': to,
      'headers': [
        for (var h = from < 1 ? 1 : from; h <= to && h <= chain.tip; h++)
          if (chain.serves(h)) {'height': h, 'header': chain.hexAt(h)},
      ],
    };
  } else if (path == '/block') {
    if (failBodies) {
      status = 500;
      body = {'ok': false};
    } else {
      try {
        body = chain.blockJson(height ?? -1);
      } on StateError {
        status = 404;
        body = {'ok': false};
      }
    }
  } else {
    return false;
  }
  req.response.statusCode = status;
  req.response.headers.contentType = ContentType.json;
  req.response.write(jsonEncode(body));
  await req.response.close();
  return true;
}
