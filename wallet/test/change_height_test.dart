import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_admit.dart';
import 'package:shear_wallet/shear_fs1.dart' show fs1ReadyHeight;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_note.dart';
import 'package:shear_wallet/shear_ristretto.dart';

import 'support/scanned_book.dart';

// Gate 3 (Raskul 26 Oct): Spendable needs a block height. This wallet's own
// change has none until a chain read gives it one, so: the chain read (R01c:
// the proven body scan; the notes route is gone) reads a held note again
// until it has a height; until then the change is
// Pending on home and the send planner does not count it; once it has its
// height and confirmations it is sendable.

int _nanos() => kBlockPotUnits.toInt() * kPoolFeeBps ~/ 10000;

/// A note whose claimed v opens, as the pool lists it: an FS-1 leaf this
/// wallet's seed admits.
Map<String, dynamic> _listed(String dest, Uint8List seed, {int? height}) {
  final d20 = hash20FromAddress(dest)!;
  final v = _nanos();
  final blind = randomScalar();
  final value = proveValue(v, blind);
  final nc = noteCommitOfDest20(d20);
  return {
    'dest': dest,
    'kind': 'pool-fee',
    'noteCommit': nc,
    'commit': value['C'],
    'admitPub': pointBytes(admitPub(admitScalarFromSeed(seed, {'kind': 'pool-fee', 'noteCommit': nc, 'commit': value['C']}))),
    'r': scalarBytes(blind),
    'valueProof': {'R': value['R'], 'z': value['z'], 'v': v},
    if (height != null) 'height': height,
  };
}

/// The same note as this wallet holds it right after posting: verified, no height.
Map<String, dynamic> _held(Map<String, dynamic> listed) {
  final held = Map<String, dynamic>.from(listed)..remove('height');
  return {
    ...held,
    'address': listed['dest'],
    'nanos': _nanos(),
    'verified': true,
    'proofChecked': true,
    'verifiedNanos': _nanos(),
  };
}

void main() {
  test('own change: Pending until mined, re-read on the pool path, then sendable', () async {
    // R01c: the change is mined in a proven body above the book's pin. The
    // tip is its spend depth and anchor-ready depth (admit_v3 readyHeight; C-013).
    final minedAt = kTestBookPinHeight + 1;
    final deep = minedAt + ShearLedger.spendableConfirmations;
    final ready = fs1ReadyHeight(minedAt)! - 1;
    final tip = deep > ready ? deep : ready;
    final chain = BodyChain(tip: tip);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) async {
      try {
        await req.drain<void>();
        if (await answerChainRead(chain, req)) return;
        req.response.headers.contentType = ContentType.json;
        final path = req.uri.path;
        if (path == '/api/wallet/balance' || path == '/balance') {
          req.response.write(jsonEncode({'ok': true, 'balance': 0}));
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
    final id = createIdentity();
    final ledger = ShearLedger(
      pool: ShearPoolClient(baseUrl: 'http://127.0.0.1:${server.port}'),
    )..bindIdentity(id);
    ledger.pinTestBook();
    ledger.restoreSealedTip(tip);
    ledger.settleTo(tip);
    final dest = ledger.syncDests(id.address, paymentCode: id.paymentCode).first;
    final mined = _listed(dest, ledger.spendSeed!, height: minedAt);
    final amount = BigInt.from(_nanos());

    // Posted change: verified, no height.
    ledger.rememberNote(_held(mined));
    expect(ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode), BigInt.zero);
    expect(ledger.unminedChangeNanos(id.address, paymentCode: id.paymentCode), amount);
    expect(ledger.destCoveringSpend(id.address, paymentCode: id.paymentCode, needNanos: amount ~/ BigInt.two), isNull,
        reason: 'the planner counts what Spendable counts');
    expect(ledger.fundsRefusal(amount ~/ BigInt.two).message, kErrChangePending);

    // The proven body at minedAt holds the mined copy. The wallet already
    // holds the commit, but a held note with no height is read again.
    chain.addRow(minedAt, {
      'kind': 'send',
      'vout': [Map<String, dynamic>.from(mined)..remove('height')..remove('dest')],
    });
    debugNotesOpenedThisScan = -1;
    final saw = await ledger.collateSpendNotes(
      restFrame: id.address,
      paymentCode: id.paymentCode,
      hostHeight: tip,
    );
    expect(saw, isTrue);
    expect(debugNotesOpenedThisScan, 1, reason: 'the heightless held note is read again');
    String hexOf(dynamic b) => b is List<int> ? b.map((x) => x.toRadixString(16).padLeft(2, '0')).join() : '$b';
    final want = hexOf(mined['commit'] as Uint8List);
    final note = ledger.notes.firstWhere((n) => hexOf(n['commit']) == want);
    expect(note['height'], minedAt);

    // With its height and confirmations the change is Spendable and sendable.
    expect(ledger.unminedChangeNanos(id.address, paymentCode: id.paymentCode), BigInt.zero);
    expect(ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode), amount);
    expect(ledger.destCoveringSpend(id.address, paymentCode: id.paymentCode, needNanos: amount ~/ BigInt.two), isNotNull);

    // A note that has its height is not read again: the next proven body
    // carries the same output again, and the scan opens nothing.
    chain.addRow(tip + 1, {
      'kind': 'send',
      'vout': [Map<String, dynamic>.from(mined)..remove('height')..remove('dest')],
    });
    debugNotesOpenedThisScan = -1;
    await ledger.collateSpendNotes(restFrame: id.address, paymentCode: id.paymentCode, hostHeight: tip + 1);
    expect(debugNotesOpenedThisScan, 0);
  }, timeout: const Timeout(Duration(minutes: 3)));
}
