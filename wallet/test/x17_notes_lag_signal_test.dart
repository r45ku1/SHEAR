import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';

import 'support/sealed_book.dart';
import 'support/she.dart';
import 'support/verified_chain.dart';

// X17 (CA, combined-1120 round 4): the thin poll's full notes pull
// (notesCollateDue -> notesLag) fires on one direct signal: a confirmed
// incoming history row, or a pending receive, with no matching sealed note
// in the book. It stops when the note lands or two pulls miss. No per-dest
// figure starts it, and a follow spec's old `spendable` map is ignored
// (C-417: no back-compat for old spec fields).

ShearTx _receive(String dest, {int? height, String id = 'rx-1'}) => ShearTx(
      id: id,
      from: 'she1-someone-else',
      to: dest,
      units: she('1.5'),
      kind: 'receive',
      height: height,
      confirmed: height != null,
    );

({ShearLedger ledger, ShearIdentity id, String dest}) _wallet({ShearPoolClient? pool}) {
  final id = createIdentity();
  final ledger = ShearLedger(pool: pool)..bindIdentity(id);
  final dest = ledger.syncDests(id.address, paymentCode: id.paymentCode).first;
  return (ledger: ledger, id: id, dest: dest);
}

bool _pullDue(ShearLedger l) => notesCollateDue(
      openCollated: true,
      readFailed: false,
      notesLag: l.notesLagSpendable,
    );

void main() {
  test('X17: a per-dest figure carried in a follow spec does not start the full notes pull', () {
    final w = _wallet();
    final spec = w.ledger.exportCreditFollow(restFrame: w.id.address, paymentCode: w.id.paymentCode, full: true);
    // An old follow spec carried a per-dest Spendable map. C-417: ignored.
    spec['spendable'] = <String, double>{w.dest: 5.0, w.ledger.payKey(w.dest): 5.0};
    w.ledger.installCreditFollow(spec);
    expect(w.ledger.exportCreditFollow(restFrame: w.id.address, paymentCode: w.id.paymentCode, full: true).containsKey('spendable'), isFalse,
        reason: 'the follow export no longer carries a per-dest Spendable map');
    expect(w.ledger.notesLagSpendable, isFalse, reason: 'no incoming row waits for a note');
    expect(_pullDue(w.ledger), isFalse);
  });

  test('X17: a confirmed incoming history row with no sealed note starts the full notes pull; its note landing stops it', () {
    final w = _wallet();
    expect(w.ledger.notesLagSpendable, isFalse);
    w.ledger.mergeChainTx(_receive(w.dest, height: 5));
    expect(w.ledger.notesLagSpendable, isTrue, reason: 'a confirmed receive at 5 and no sealed note for it');
    expect(_pullDue(w.ledger), isTrue);
    // A sealed note on the same dest at another height is not this row's note.
    w.ledger.rememberNote(sealedNoteOn(w.dest, seedOf(w.id), 7000000, height: 4));
    expect(w.ledger.notesLagSpendable, isTrue, reason: 'the note at 4 is not the receive at 5');
    w.ledger.rememberNote(sealedNoteOn(w.dest, seedOf(w.id), 1500000000, height: 5));
    expect(w.ledger.notesLagSpendable, isFalse, reason: 'the receive at 5 has its sealed note');
    expect(_pullDue(w.ledger), isFalse);
  });

  test('X17: a pending receive with no sealed note starts the full notes pull', () {
    final w = _wallet();
    w.ledger.mergeChainTx(_receive(w.dest));
    expect(w.ledger.notesLagSpendable, isTrue);
    w.ledger.rememberNote(sealedNoteOn(w.dest, seedOf(w.id), 1500000000, height: 6));
    expect(w.ledger.notesLagSpendable, isFalse, reason: 'a sealed note landed on the receive dest');
  });

  test('X17: two notes pulls that miss stop the full notes pull for that row', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final chain = VerifiedChain(pinHeight: 20);
    server.listen((req) async {
      req.response.headers.contentType = ContentType.json;
      final path = req.uri.path;
      if (path == '/notes' || path == '/api/wallet/notes') {
        req.response.write(jsonEncode({'ok': true, 'notes': const []}));
      } else if (path == '/stats' || path == '/api/stats') {
        req.response.write(jsonEncode({
          'ok': true,
          'height': 21,
          'header': chain.hexAt(21),
          'magic': 'shear-testnet-v11',
          'network': 'shear-testnet-v11',
        }));
      } else {
        req.response.statusCode = 404;
        req.response.write('{"ok":false}');
      }
      await req.response.close();
    });
    final id = createIdentity();
    final ledger = ShearLedger(pool: ShearPoolClient(baseUrl: 'http://127.0.0.1:${server.port}'))..bindIdentity(id);
    final dest = ledger.syncDests(id.address, paymentCode: id.paymentCode).first;
    await chain.verify(ledger, 21);
    ledger.mergeChainTx(_receive(dest, height: 12));
    expect(ledger.notesLagSpendable, isTrue);
    Future<void> pull() => ledger.followOffUiNanos(
          restFrame: id.address,
          paymentCode: id.paymentCode,
          full: false,
          chain: true,
          spendableFirst: true,
        );
    await pull();
    expect(ledger.notesLagSpendable, isTrue, reason: 'one pull missed: the row still waits');
    await pull();
    expect(ledger.notesLagSpendable, isFalse, reason: 'two pulls missed: the background pull stops');
  }, timeout: const Timeout(Duration(minutes: 2)));
}
