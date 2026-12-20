// R01c test 2: one mutation per removed call.
//
// Each read that names the wallet to a node is gone from the source, so
// putting one back turns this file red by name. Source pins: the calls are
// private or have no caller a behaviour test could reach one by one.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final ledger = File('lib/shear_ledger.dart').readAsStringSync();
  final reserve = File('lib/shear_reserve.dart').readAsStringSync();
  final mainSrc = File('lib/main.dart').readAsStringSync();
  final cli = File('lib/shear_cli.dart').readAsStringSync();
  final confirm = File('lib/shear_public_confirm.dart').readAsStringSync();

  void gone(String name, String src, String needle) {
    test('removed: $name', () {
      expect(src.contains(needle), isFalse, reason: needle);
    });
  }

  group('client methods that name the wallet', () {
    gone('balance()', ledger, 'Future<Map<String, dynamic>> balance(');
    gone('history()', ledger, 'Future<Map<String, dynamic>> history(');
    gone('notes()', ledger, 'Future<Map<String, dynamic>> notes(');
    gone('explorerHistory()', ledger, 'Future<Map<String, dynamic>> explorerHistory(');
    gone('registerView()', ledger, 'Future<Map<String, dynamic>> registerView(');
    gone('reservePortal()', ledger, 'Future<Map<String, dynamic>> reservePortal(');
    gone('nodeReserve()', ledger, 'Future<Map<String, dynamic>> nodeReserve(');
  });

  group('routes and the opening header', () {
    gone('GET /api/wallet/balance', ledger, '/api/wallet/balance');
    gone('GET and POST /api/wallet/history', ledger, "'/api/wallet/history");
    gone('GET /notes', ledger, "'/notes?address=");
    gone('GET /api/wallet/notes', ledger, '/api/wallet/notes');
    gone('POST /api/explorer/history', ledger, '/api/explorer/history');
    gone('POST /api/wallet/register', ledger, '/api/wallet/register');
    gone('GET /api/vault/reserve?dest=', ledger, '/api/vault/reserve?dest=');
    gone('GET /reserve?address=', ledger, '/reserve?address=');
    gone('the X-Shear-Open header', ledger, 'X-Shear-Open');
  });

  group('call sites', () {
    gone('_readNodeBalance', ledger, '_readNodeBalance(');
    gone('_balancesFor', ledger, '_balancesFor(');
    gone('_balanceWithOne504Retry', ledger, '_balanceWithOne504Retry(');
    gone('_probeNotesRoute', ledger, '_probeNotesRoute(');
    gone('the notes read in collateSpendNotes and syncCredits', ledger, 'pool!.notes(');
    gone('the node history read', ledger, 'pool!.history(');
    gone('the pane per-portal read', reserve, 'pool.reservePortal(');
    gone('the pane own-node read', reserve, 'pool.nodeReserve(');
  });

  group('copy that describes a leak the wallet no longer has', () {
    gone('history requests carry your view key', confirm, 'history requests carry your view key');
    gone('LAN http exposes your read openings', mainSrc, 'exposes your read openings');
  });

  group('a plain send carries no spend key (D9)', () {
    final start = ledger.indexOf('Map<String, dynamic> walletSendBody(');
    final lock = ledger.indexOf("if (kind == 'lock')", start);
    final end = ledger.indexOf('\n}\n', start);

    test('the send body builder exists and has a flow part', () {
      expect(start, greaterThan(0));
      expect(lock, greaterThan(start));
      expect(end, greaterThan(lock));
    });

    test('the flow part posts no spendPub and no sig', () {
      final flow = ledger.substring(start, lock);
      expect(flow.contains("'spendPub'"), isFalse, reason: 'a send posts a spend key');
      expect(flow.contains("'sig'"), isFalse, reason: 'a send posts a spend signature');
    });

    test('no part of the builder posts a spend key, from, to, an opening or a portal opening', () {
      final all = ledger.substring(start, end);
      for (final key in ["'spendPub'", "'sig'", "'from'", "'to'", "'open'", "'portalOpen'"]) {
        expect(all.contains('$key:'), isFalse, reason: key);
      }
    });

    test('a plain send is not signed with the spend key, so no stored merge body can hold one', () {
      // signSpendWire is the only maker of sig and spendPub, and only plain
      // sends call it (lock, withdraw and roll sign elsewhere). A send, a
      // merge and a re-post of a stored merge build their body without it,
      // so nothing calls it: at most its own definition is left.
      expect('signSpendWire('.allMatches(ledger).length, lessThanOrEqualTo(1),
          reason: 'signSpendWire still has a caller');
    });

    test('the fee weight does not pad for a signature and a key', () {
      final levy = File('lib/shear_levy.dart').readAsStringSync();
      expect(levy.contains("'spendPub'"), isFalse);
      expect(levy.contains("'sig'"), isFalse);
    });
  });

  test('history is a local read in the UI and the CLI', () {
    // syncHistory stays as the name of the local read; it takes no network
    // client. The two callers that passed the identity address still call it.
    expect(mainSrc.contains('syncHistory('), isTrue);
    expect(cli.contains('syncHistory('), isTrue);
    final start = ledger.indexOf('Future<List<ShearTx>> syncHistory(');
    expect(start, greaterThan(0));
    final end = ledger.indexOf('\n  }\n', start);
    expect(end, greaterThan(start));
    final body = ledger.substring(start, end);
    expect(body.contains('pool!.'), isFalse, reason: 'syncHistory makes no request');
    expect(body.contains('destProofOpen('), isFalse, reason: 'syncHistory builds no opening');
  });
}
