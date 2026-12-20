// W23 shared helpers (the funded CLI book, the balance and saved-book reads) for
// w23_cli_reserve_test.dart and w23_cli_reserve_b_test.dart. The file was split
// under the wallet suite per-file cap (wallet_suite.sh, 1800 s; skeptic REDS 29 Nov).
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_admit.dart';
import 'package:shear_wallet/shear_cli.dart';
import 'package:shear_wallet/shear_fs1.dart' show fs1ReadyHeight, fs1WalletAnchor;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_native_prove.dart' show nativeSealNote;
import 'package:shear_wallet/shear_note.dart';
import 'package:shear_wallet/shear_reserve.dart';
import 'package:shear_wallet/shear_ristretto.dart';
import 'package:shear_wallet/shear_session.dart';
import 'package:shear_wallet/shear_withdraw.dart' show vaultLeafNote;

import 'flux_root.dart';
import 'scanned_book.dart';
import 'sealed_book.dart';
import 'she.dart';

// W4: the lock refusal when the node's note set does not hold the note.
const kW23NoteSetMissing = "The node's note set does not hold this note yet. Try again once the node has synced.";

// R1: the line `reserve roll` refuses with.
const kW23RollNotAvailable = 'Roll-over is not available in this version.';


/// A funded CLI wallet on a served chain (as the X1/X7 CLI lock case builds
/// it): one 4 SHE block reward at spend depth, a saved stake of pi with its
/// vault lock row (its sealed output and vote leaf), a census row for the
/// vault epochs. [matured] (Z14): the leaf is a real pi lock leaf of this
/// seed's first portal, its tranche (epoch 0) is in the vault's tranche
/// book, and the chain is two epochs on with the portal's withdraw slot
/// passed.
Future<
    ({
      String store,
      List<String> seen,
      List<Map<String, dynamic>> posts,
      Future<({int code, String out, String err})> Function(List<String>, {String? rpc}) cli,
      BodyChain chain,
      int port,
      List<int> refuseFrom,
    })> w23FundedDryBook(
        {bool matured = false,
        int extraNanos = 0,
        int epochBps = 500,
        bool fluxNotes = true,
        bool foreignFlux = false,
        bool rememberReserve = true,
        bool stakeAboveCursor = false,
        bool unstampedSubset = false,
        List<int> morePots = const [],
        int stakeLeaves = 1}) async {
  final dir = await Directory.systemTemp.createTemp('shear-z5-');
  addTearDown(() => dir.delete(recursive: true));
  final store = '${dir.path}/w.shewall';
  final pw = File('${dir.path}/pw')..writeAsStringSync('z5-cli-password');
  expect(
    await runShearCli(['create', '--store', store, '--password-file', pw.path],
        stdout: StringBuffer(), stderr: StringBuffer(), env: const {}),
    0,
  );
  final session = ShearSession(store: File(store));
  await session.loadOrCreate();
  final id = await session.unlock('z5-cli-password');
  final book = ShearLedger();
  bindCliLedger(book, id, session);
  final dest = book.syncDests(id.address, paymentCode: id.paymentCode).first;
  final seed = book.spendSeed!;
  final v = 4 * kUnitsPerShe;
  var pot = nativeSealNote(v, dest20: hash20FromAddress(dest)!, kind: 'pot');
  pot = attachAdmitPub(pot, admitBase: pointFrom(admitBaseBytes(seed)));
  final row = compactSealedVout(pot)..remove('address');
  // V3: a second mined note in the same coinbase, when asked for.
  final pot2 = extraNanos > 0
      ? attachAdmitPub(nativeSealNote(extraNanos, dest20: hash20FromAddress(dest)!, kind: 'pot'),
          admitBase: pointFrom(admitBaseBytes(seed)))
      : null;
  // More mined notes in the same coinbase (a send of several batches).
  final more = [
    for (final n in morePots)
      attachAdmitPub(nativeSealNote(n, dest20: hash20FromAddress(dest)!, kind: 'pot'),
          admitBase: pointFrom(admitBaseBytes(seed))),
  ];
  // W4: a note of someone else, for a node set that holds none of this wallet's.
  final foreignNote = attachAdmitPub(nativeSealNote(v, dest20: Uint8List(20)..[0] = 7, kind: 'pot'),
      admitBase: pointFrom(admitBaseBytes(randomBytes(32))));
  final minedAt = kTestBookPinHeight + 1;
  final deep = minedAt + ShearLedger.spendableConfirmations;
  final ready = fs1ReadyHeight(minedAt)! - 1;
  final chain = BodyChain.fromGenesis(pinHeight: kTestBookPinHeight, tip: deep > ready ? deep : ready);
  chain.addRow(minedAt, {
    'coinbase': true,
    'vout': [
      row,
      if (pot2 != null) compactSealedVout(pot2)..remove('address'),
      for (final m in more) compactSealedVout(m)..remove('address'),
    ],
  });
  // The census of the vault epochs this book can be in (the vote reads it
  // from the scanned bodies).
  chain.addRow(minedAt + 1, {
    'coinbase': true,
    'epochCensusCommit': [
      for (var e = 0; e < 4; e++) {'epoch': e, 'leafCount': stakeLeaves, 'openHeight': minedAt + 1},
    ],
  });
  final reserveDest = book.currentDest(id.address, paymentCode: id.paymentCode);
  // The wallet's own pi vault lock as it keeps it after its lock (one row:
  // the sealed lock output and its vote leaf, as lock_row_shape_test's row),
  // verified, and body-proven at the pin like every note an earlier scan
  // proved there. A session keeps only verified rows.
  final leafScalar = scalarBytes(randomScalar());
  final leafBlind = scalarBytes(randomScalar());
  final portal = portalsFromSeed(seed, 1).first['portalId'] as String;
  final leafNote = matured
      ? vaultLeafNote(amount: kPiSheNanos, scalar: leafScalar, blind: leafBlind, unlock: 0)
      : (Uint8List(64)..[0] = 1);
  final stake = sealedNoteOn(dest, seed, kPiSheNanos, height: stakeAboveCursor ? chain.tip + 1 : kTestBookPinHeight)
    ..['kind'] = 'lock'
    ..['vaultLock'] = true
    ..remove('spendSeed')
    ..['scalar'] = leafScalar
    ..['blind'] = leafBlind
    ..['note'] = leafNote
    ..['amount'] = kPiSheNanos
    ..['epochs'] = matured ? [0] : [0, 1, 2, 3]
    ..['unlock'] = 0
    ..['bodyProven'] = true;
  if (matured) {
    stake
      ..['withdrawPeriod'] = 0
      ..['portalId'] = portal
      ..['lockIndex'] = 0;
  }
  // A second pi leaf of the same portal (a vote of two leaves).
  final stake2 = stakeLeaves < 2
      ? null
      : (sealedNoteOn(dest, seed, kPiSheNanos, height: kTestBookPinHeight)
        ..['kind'] = 'lock'
        ..['vaultLock'] = true
        ..remove('spendSeed')
        ..['scalar'] = scalarBytes(randomScalar())
        ..['blind'] = scalarBytes(randomScalar())
        ..['note'] = (Uint8List(64)..[0] = 2)
        ..['amount'] = kPiSheNanos
        ..['epochs'] = [0, 1, 2, 3]
        ..['unlock'] = 0
        ..['bodyProven'] = true);
  String hexOf(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

  final now = DateTime.now().millisecondsSinceEpoch;
  // Matured: the chain epoch began long enough ago that epoch 0's close and
  // the portal's slot (within two epochs of it) have passed.
  final epochStart = matured ? now - 3 * kReserveEpochMs : now - 1000;
  final posts = <Map<String, dynamic>>[];
  // The node refuses every post from this one on (1 is the first); 0: none.
  final refuseFrom = <int>[0];
  var refused = 0;
  final seen = <String>[];
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(() => server.close(force: true));
  server.listen((req) async {
    try {
      final body = await utf8.decodeStream(req);
      seen.add(req.uri.path);
      if (await answerChainRead(chain, req)) return;
      req.response.headers.contentType = ContentType.json;
      final path = req.uri.path;
      if (path.endsWith('/history')) {
        req.response.write(jsonEncode({'ok': true, 'txs': const []}));
      } else if (path == '/api/vault/reserve') {
        // The public vault view and its tranche book (one read).
        req.response.write(jsonEncode({
          'ok': true,
          'vault': {'chainEpoch': 2, 'chainEpochStartMs': epochStart, 'epochBps': epochBps},
          'tranches': [
            if (matured) {'portalId': portal, 'epoch': 0, 'commit': hexOf(leafNote.sublist(32, 64)), 'remainMs': 0},
          ],
        }));
      } else if (path == '/fluxset' || path == '/api/wallet/fluxset') {
        final want = fs1WalletAnchor(chain.tip + 1);
        // r46c CA P3-6: the row names the root of the leaves served.
        req.response.write(jsonEncode(fluxWithRoots(<String, dynamic>{
          'pubs': [
            if (fluxNotes) pot['admitPub'],
            if (fluxNotes && pot2 != null) pot2['admitPub'],
            if (fluxNotes) for (final m in more) m['admitPub'],
            if (foreignFlux) foreignNote['admitPub'],
          ],
          'commits': [
            if (fluxNotes) pot['commit'],
            if (fluxNotes && pot2 != null) pot2['commit'],
            if (fluxNotes) for (final m in more) m['commit'],
            if (foreignFlux) foreignNote['commit'],
          ],
          'height': chain.tip,
          'anchors': [
            {'height': want, 'n': (pot2 == null ? 1 : 2) + more.length},
          ],
          'spendTags': const [],
        })));
      } else if (path == '/api/wallet/send') {
        final posted = Map<String, dynamic>.from(jsonDecode(body) as Map);
        if (refuseFrom[0] > 0 && posts.length + refused + 1 >= refuseFrom[0]) {
          refused++;
          req.response.write(jsonEncode({'ok': false, 'reason': 'refused'}));
          await req.response.close();
          return;
        }
        posts.add(posted);
        // A node echoes the accepted tx (a flow send reads it back).
        final id = 'tx-${posts.length}';
        req.response.write(jsonEncode({
          'ok': true,
          'id': id,
          'tx': {'id': id, 'to': (posted['to'] ?? '').toString(), 'kind': (posted['kind'] ?? 'send').toString()},
        }));
      } else {
        req.response.statusCode = 404;
        req.response.write('{"ok":false}');
      }
      await req.response.close();
    } catch (_) {
      try {
        req.response.statusCode = 500;
        await req.response.close();
      } catch (_) {}
    }
  });
  debugCliCheckpoint = chain.pin;
  addTearDown(() => debugCliCheckpoint = null);
  final base = 'http://127.0.0.1:${server.port}';

  // The file is the one a wallet holds after a read that reached the
  // verified tip: its cursor, the leaves and census the cursor proved and
  // the whole stamp, saved as the app and the CLI save them, with the stake
  // row an earlier scan proved under that cursor. A file that names a
  // body-proven row above its own cursor is not such a file: the scan checks
  // that row against the body it proves at that height (C-548), and a file
  // with no stamp is read again from block 1 before a send plans.
  final reader = ShearPoolClient(baseUrl: base)..useOwnNode(base);
  final read = ShearLedger(pool: reader)..followWorker = true;
  bindCliLedger(read, id, session);
  await read.syncCreditsNanos(id.address, paymentCode: id.paymentCode);
  reader.close();
  expect(read.bodyScanTo, chain.tip, reason: 'the fixture read reached the tip: ${read.spendableReadError}');
  final leaves = read.exportProvenLeaves();
  expect(leaves?['whole'], 1, reason: 'the fixture file is stamped at the verified tip');
  // A file the fixed code did not stamp, holding one note short of the
  // chain's (the 4 SHE reward is missing), its cursor at the tip.
  final readNotes = read.exportNotesForSession();
  final savedNotes = [
    for (final n in readNotes)
      if (!unstampedSubset || '${n['nanos'] ?? n['verifiedNanos']}' != '$v') n,
  ];
  if (unstampedSubset) {
    leaves!.remove('whole');
    expect(savedNotes, hasLength(readNotes.length - 1), reason: 'the saved subset leaves the 4 SHE note out');
  }
  session
    ..rememberedDests = read.exportedDests()
    ..rememberedStealth = read.exportStealthDests()
    ..rememberedDestCount = read.destCount
    ..rememberedDestIndex = read.destIndex
    ..rememberedSealedHeight = read.savedRestoreTip
    ..rememberedOpenedProofs = read.exportOpenedProofs()
    ..rememberedNotes = [...savedNotes, stake, if (stake2 != null) stake2]
    ..rememberedLockDebitRows = read.exportLockDebitRows()
    ..rememberedMerges = read.exportMergesForSession()
    ..rememberedNotesCovered = read.notesCovered
    ..rememberedBodyProof = read.bodyProofRequired
    ..rememberedBodyScanTo = read.bodyScanTo
    ..rememberedBodyLeaves = leaves
    ..rememberedChainGenesis = read.chainGenesis
    ..rememberedTxs = [for (final t in read.transactions) if (t.kind != 'sample') t.toJson()];
  // U2: a restored session has no saved vault snapshot.
  if (rememberReserve) {
    session.rememberedReserve = {'dest': reserveDest, 'staked': stakeLeaves * kPiSheNanos, 'idle': 0, 'joined': true};
  }
  await session.persistDurable();
  // C-548: the stake row says a body proved it one block above the saved
  // cursor, and the chain's block there does not carry it.
  if (stakeAboveCursor) {
    chain.tip += 1;
    chain.mineServed();
  }
  seen.clear();

  Future<({int code, String out, String err})> cli(List<String> args, {String? rpc}) async {
    final out = StringBuffer();
    final err = StringBuffer();
    final code = await runShearCli(
      [...args, '--store', store, '--password-file', pw.path, '--rpc', rpc ?? base],
      stdout: out,
      stderr: err,
      env: const {},
    );
    return (code: code, out: out.toString(), err: err.toString());
  }

  return (store: store, seen: seen, posts: posts, cli: cli, chain: chain, port: server.port, refuseFrom: refuseFrom);
}

/// `shear balance --json` as a new command: the two figures as exact units.
/// A field that is not a figure (`syncing`, or null for unknown units) throws.
Future<({BigInt spendable, BigInt pending})> w23CliBalance(
  Future<({int code, String out, String err})> Function(List<String>, {String? rpc}) cli,
) async {
  final r = await cli(['balance', '--json']);
  expect(r.code, 0, reason: r.err);
  final body = jsonDecode(r.out.trim().split('\n').last) as Map<String, dynamic>;
  return (
    spendable: she(body['spendable'] as String),
    pending: she(body['pending'] as String),
  );
}

/// The saved file bound and read against the stand-in node, as the next
/// command does: how many unspent notes are worth [nanos], and the history
/// rows of that amount that are not confirmed (kind, height, id prefix).
Future<({int notes, List<String> rows})> w23ReadBook(String store, int port, int nanos) =>
    w23ReadBookOf(store, port, [nanos]);

/// [w23ReadBook] for a change that is several coins (Jacob's Ladder, C-708):
/// the unspent notes worth any of [amounts], and the unconfirmed history rows
/// of any of them.
Future<({int notes, List<String> rows})> w23ReadBookOf(String store, int port, List<int> amounts) async {
  final want = {for (final a in amounts) '$a'};
  final s = ShearSession(store: File(store));
  await s.loadOrCreate();
  final id = await s.unlock('z5-cli-password');
  final base = 'http://127.0.0.1:$port';
  final client = ShearPoolClient(baseUrl: base)..useOwnNode(base);
  final ledger = ShearLedger(pool: client)..followWorker = true;
  bindCliLedger(ledger, id, s);
  await ledger.syncCreditsNanos(id.address, paymentCode: id.paymentCode);
  client.close();
  return (
    notes: ledger.notes.where((n) => n['spent'] != true && want.contains('${n['nanos'] ?? n['verifiedNanos']}')).length,
    rows: [
      for (final t in ledger.transactions)
        if (!t.confirmed && want.contains('${t.units}')) '${t.kind}@${t.height}:${t.id.split(':').first.split('-').take(2).join('-')}',
    ],
  );
}

/// The saved file bound as the next process binds it, with no read: the
/// unmined change it holds, the incoming it holds, and how many unspent saved
/// rows are worth [changeNanos].
Future<({BigInt change, BigInt incoming, int rows})> w23SavedPending(String store, int changeNanos) async {
  final s = ShearSession(store: File(store));
  await s.loadOrCreate();
  final id = await s.unlock('z5-cli-password');
  final ledger = ShearLedger();
  bindCliLedger(ledger, id, s);
  return (
    change: ledger.unminedChangeNanos(id.address, paymentCode: id.paymentCode),
    incoming: ledger.unconfirmedIncomingNanos(id.address, paymentCode: id.paymentCode),
    rows: s.rememberedNotes
        .where((n) => n['spent'] != true && '${n['nanos'] ?? n['verifiedNanos']}' == '$changeNanos')
        .length,
  );
}

/// The saved file alone, as the next process loads it: the cursor, the
/// history kinds and how many saved notes are spent.
Future<({int scanTo, int notes, int spent, List<String> kinds})> w23SavedBook(String store) async {
  final s = ShearSession(store: File(store));
  await s.loadOrCreate();
  await s.unlock('z5-cli-password');
  return (
    scanTo: s.rememberedBodyScanTo,
    notes: s.rememberedNotes.length,
    spent: s.rememberedNotes.where((n) => n['spent'] == true).length,
    kinds: [for (final t in s.rememberedTxs) (t['kind'] ?? '').toString()],
  );
}
