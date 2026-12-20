// Test support: a wallet book funded the way a live wallet is, from real
// sealed notes (a real Pedersen commit, range proof and admit key), never from
// a bare round credit or a pool figure. The note set the FS-1 prover spends
// from is served by [SealedNotePool], so a lock or a send builds a real FS-1
// spend over those notes and posts the real body.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_admit.dart';
import 'package:shear_wallet/shear_fs1.dart' show fs1ReadyHeight, fs1WalletAnchor;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_vault_reward.dart' show hiddenChangeNote;

import 'flux_root.dart';
import 'spend_chain.dart';
import 'scanned_book.dart';

Uint8List seedOf(ShearIdentity id) => Uint8List.fromList([
      for (var i = 0; i < 32; i++) int.parse(id.seedHex.substring(i * 2, i * 2 + 2), radix: 16),
    ]);

/// A real sealed note of [nanos] on [dest], mined at [height] (null: not mined).
Map<String, dynamic> sealedNoteOn(
  String dest,
  Uint8List seed,
  int nanos, {
  int? height,
}) {
  final note = hiddenChangeNote(
    nanos,
    hash20FromAddress(dest)!,
    spendSeed: seed,
    admitBase: admitPub(admitBaseScalar(seed)),
  );
  expect(note, isNotNull, reason: 'a real sealed note (admit library loaded)');
  return {
    ...note!,
    'address': dest,
    'dest': dest,
    'kind': 'send',
    'nanos': nanos,
    'spendSeed': seed,
    'verified': true,
    if (height != null) 'height': height,
  }..removeWhere((k, _) => debugSealedNotesSlim && k == 'rangeProof');
}

/// combined-1120 save (slim rows): while true, the notes a test book holds are
/// stored without their range proof, as a wallet loaded from slim session
/// rows holds them. save_slim_spend_paths_test.dart runs the spend suites
/// this way.
bool debugSealedNotesSlim = false;

/// Pool transport double: serves the live note set the notes above sit in,
/// and records every body the wallet posts. Nothing it returns is a balance.
class SealedNotePool extends ShearPoolClient with ServesGenesisHeader, ServesBodyChain {
  SealedNotePool()
      : super(
          baseUrl: 'http://127.0.0.1:9',
          http: HttpClient()..connectionTimeout = const Duration(milliseconds: 50),
        );

  final List<Uint8List> pubs = [];
  final List<Uint8List> commits = [];
  final List<Map<String, dynamic>> anchors = [];
  final List<Map<String, dynamic>> posts = [];

  /// The block height of each leaf, in set order (the block a leaf was
  /// added at, by [addLive]). A run of one height is one block.
  final List<int> leafHeights = [];

  /// r46b CA P3-8: leaves per page, in whole blocks (at least one block a
  /// page), as node/src/flux_page.js pages by bytes. 0: the whole set in one
  /// page (more: false), the default. Paging needs [follow] (the page names
  /// its tip) and leaves added at rising heights.
  int pageLeaves = 0;

  /// Every since the wallet named to [fluxset], in order.
  final List<String?> fluxSinces = [];

  /// Wallet whose tip this set is served at. The row is that tip's one
  /// anchor, recomputed on each read, not the leaf's mine height.
  ShearLedger? follow;

  /// Adds [note] to the live set, with an FS-1 anchor at [height] covering it.
  void addLive(Map<String, dynamic> note, int height) {
    pubs.add(Uint8List.fromList(note['admitPub'] as List<int>));
    commits.add(Uint8List.fromList(note['commit'] as List<int>));
    leafHeights.add(height);
    // One public anchor covers the whole live set. A second height would
    // let a later leaf pick a different row.
    if (anchors.length == 1) {
      anchors[0]['n'] = pubs.length;
      return;
    }
    anchors.add({'height': height, 'n': pubs.length});
  }

  /// The stand-in block hash at [height] (this double keeps no blocks).
  static String blockHashAt(int height) =>
      sha256.convert(utf8.encode('sealed-book-block:$height')).toString();

  /// One public fluxset page for this live set, on the wire
  /// node/src/flux_page.js serves (r46b CA P3-8: from, n, full, cursor and
  /// more, as the wallet's paged read takes them). A followed wallet is
  /// served the anchor every wallet at that tip names, plus the sealed height
  /// that names it. [since] names a block this double served as a cursor;
  /// any other since, or none, is the read from genesis (full: true).
  Map<String, dynamic> servedFluxset({List<Object>? spendTags, String? since}) {
    final inclusion = follow?.tipHeight ?? 0;
    final want = fs1WalletAnchor(inclusion);
    final List<Map<String, dynamic>> rows;
    if (want != null && pubs.isNotEmpty) {
      rows = <Map<String, dynamic>>[
        {'height': want, 'n': pubs.length},
      ];
    } else {
      rows = anchors;
    }
    final sealed = inclusion >= 2 ? inclusion - 1 : null;
    final named = sealed != null && want != null;
    // Where the page starts: after the last leaf of the block [since] names.
    var from = 0;
    var full = true;
    final m = since == null ? null : RegExp(r'^(\d{1,10})\.([0-9a-f]{64})$').firstMatch(since);
    if (m != null && m[2] == blockHashAt(int.parse(m[1]!))) {
      final h = int.parse(m[1]!);
      final end = leafHeights.lastIndexOf(h);
      if (end >= 0) {
        from = end + 1;
        full = false;
      }
    }
    // Whole blocks, at least one, up to [pageLeaves] leaves (0: all).
    var n = pubs.length;
    final paged = pageLeaves > 0 && named;
    if (paged && from < pubs.length) {
      n = from;
      while (n < pubs.length) {
        final h = leafHeights[n];
        var end = n;
        while (end < pubs.length && leafHeights[end] == h) {
          end++;
        }
        if (n > from && end - from > pageLeaves) break;
        n = end;
      }
    }
    final c = n > 0 ? leafHeights[n - 1] : 0;
    final whole = from == 0 && n == pubs.length;
    return <String, dynamic>{
      'ok': true,
      if (named) 'height': sealed,
      // r46c CA P3-6: each row names the root over its whole prefix of the
      // set (not only this page's leaves), as the node's row does.
      'anchors': fluxAnchorsWithRoots(rows, pubs, commits),
      'from': from,
      'n': n,
      'pubs': whole ? pubs : pubs.sublist(from, n),
      'commits': whole ? commits : commits.sublist(from, n),
      // A paged set names its tags on its first page only.
      'spendTags': !paged || from == 0 ? (spendTags ?? const <Object>[]) : const <Object>[],
      if (full) 'full': true,
      if (c >= 1) 'cursor': '$c.${blockHashAt(c)}',
      'more': n < pubs.length,
    };
  }

  @override
  Future<Map<String, dynamic>> fluxset({String? since}) async {
    fluxSinces.add(since);
    return servedFluxset(since: since);
  }

  @override
  Future<Map<String, dynamic>> reserveTrancheBook() async => {'ok': true, 'tranches': const []};

  /// Answers postRaw as the test says; null answers ok.
  Map<String, dynamic>? Function(Map<String, dynamic> body, int nth)? postRawAnswer;

  @override
  Future<Map<String, dynamic>> postRaw(Map<String, dynamic> body) async {
    posts.add(body);
    return postRawAnswer?.call(body, posts.length) ?? {'ok': true, 'id': body['id'] ?? 'tx-${posts.length}'};
  }
}

/// A wallet at [tip] holding one real note of [nanos] on a receive dest
/// (not the mining mailbox), mined at [height] and in the live note set.
class SealedBook {
  SealedBook._(this.id, this.seed, this.ledger, this.pool, this.from);

  final ShearIdentity id;
  final Uint8List seed;
  final ShearLedger ledger;
  final SealedNotePool pool;
  final String from;

  static SealedBook fund(
    List<int> nanosEach, {
    int height = 1,
    int? tip,
    ShearIdentity? identity,
    SealedNotePool? notePool,
  }) {
    final id = identity ?? createIdentity();
    final seed = seedOf(id);
    final pool = notePool ?? SealedNotePool();
    final ledger = ShearLedger(pool: pool)..bindIdentity(id);
    pool.follow = ledger;
    ledger.spendSeed = seed;
    final from = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
    for (final nanos in nanosEach) {
      final note = sealedNoteOn(from, seed, nanos, height: height);
      ledger.rememberNote(note);
      pool.addLive(note, height);
    }
    // anchor-ready depth (admit_v3 readyHeight; C-013): Spendable from the confirmations a send needs and an anchor holding the note.
    final deep = height + ShearLedger.spendableConfirmations;
    final ready = fs1ReadyHeight(height)! - 1;
    final at = tip ?? (deep > ready ? deep : ready);
    ledger.noteLiveHeight(at);
    ledger.settleTo(at);
    // R01c: a funded book stands for a wallet whose scan reached the tip.
    ledger.scanToTip();
    final shared = fs1WalletAnchor(ledger.tipHeight);
    if (shared != null && pool.pubs.isNotEmpty) {
      pool.anchors
        ..clear()
        ..add({'height': shared, 'n': pool.pubs.length});
    }
    ledger.recheckRestFrameSpendableNanos(id.address, paymentCode: id.paymentCode);
    return SealedBook._(id, seed, ledger, pool, from);
  }

  int get spendableUnits {
    ledger.recheckRestFrameSpendableNanos(id.address, paymentCode: id.paymentCode);
    return ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode).toInt();
  }
}
