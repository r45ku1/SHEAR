// What the wallet finds in the chain and what it may spend (C-519: every figure from the chain;
// Spendable is what a send can use), against the shared vector crypto/vectors/qr_wallet_notes.json:
// for each wallet, the same notes (place, value, rho, nullifier, the key slot that opened it, the
// block that spent it) and the same Spendable after every block as the chain's reference wallet,
// which the builders' own record confirmed. A main code, a private code (PL-5 C), a restore that
// tries all 9 keys, the same from a record with an earlier wallet's tick "I never made a private
// code" (which counts for nothing: Owner, 25 Dec 2026), and a stranger.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_tree.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/qr/qr_wire.dart';

import 'support/qr_old_wallet_file.dart';

Uint8List _b(Object? h) {
  final s = h as String;
  return Uint8List.fromList(List<int>.generate(s.length ~/ 2, (i) => int.parse(s.substring(2 * i, 2 * i + 2), radix: 16)));
}

String _h(Uint8List b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

Map<String, Object?> _note(QrOwnNote n) => {
      'height': n.height,
      'position': n.position,
      'value': n.value.toString(),
      'asset': _h(n.asset),
      'd': _h(n.d),
      'rho': _h(n.rho),
      'nf': _h(n.nf),
      'slot': n.slot,
      'spentAt': n.spentAt,
    };

void main() {
  final skip = Platform.environment['SHEAR_QR_WALLET_LIB'] == null ? 'needs the wallet native library (SHEAR_QR_WALLET_LIB)' : null;
  final v = jsonDecode(File('../crypto/vectors/qr_wallet_notes.json').readAsStringSync()) as Map<String, dynamic>;
  final blocks = (v['blocks'] as List).cast<Map<String, dynamic>>();
  final wallets = (v['wallets'] as Map).cast<String, Map<String, dynamic>>();

  // Each wallet as the vector reads it, and what it is told about its private codes.
  QrWalletLedger ledgerOf(String name) {
    final keys = QrWalletKeys.fromSeed(_b(wallets[name]!['seed']));
    final codes = switch (name) {
      'alice' || 'bob' => QrPrivateCodes.fresh(birth: 0),
      'aliceNeverMade' => QrPrivateCodes.decode(testTickedCodes(QrPrivateCodes.restored(birth: 0).encode())),
      _ => QrPrivateCodes.restored(birth: 0),
    };
    return QrWalletLedger(keys: keys, codes: codes);
  }

  for (final name in wallets.keys) {
    test('$name: the notes and Spendable after every block are the chain\'s', () {
      // The vector's own view of the ticked wallet is that of one that tries its main key only: no
      // wallet does that any more. It finds what the seed holds.
      final want = wallets[name == 'aliceNeverMade' ? 'aliceRestored' : name]!['view'] as Map<String, dynamic>;
      final ledger = ledgerOf(name);
      final spendable = <String>[];
      for (final b in blocks) {
        final height = b['height'] as int;
        // Alice makes her private code at the block the vector names.
        if (name == 'alice' && height == wallets[name]!['privateAt']) {
          expect(ledger.codes.make(ledger.keys, height: height).slot, 1);
        }
        final r = ledger.addBlock(height, _b(b['header']), qrWireDecode(_b(b['served'])));
        expect(r.ok, isTrue, reason: '$name block $height: ${r.reason}');
        spendable.add(ledger.spendable.toString());
      }
      expect(ledger.notes.map(_note).toList(), (want['notes'] as List).cast<Map<String, dynamic>>());
      expect(spendable, (want['spendable'] as List).cast<String>());
      expect(ledger.height, blocks.length);
      // A code a note was found for is listed as made, whoever made it.
      expect(ledger.codes.list(ledger.keys).map((c) => c.slot).toSet(), {for (final n in ledger.notes) if (n.slot > 0) n.slot});
      // Every unspent note it holds can be spent: its path in the tree leads to the tree's root.
      for (final n in ledger.notes.where((n) => n.spentAt == null)) {
        expect(_h(qrPathRoot(n.cm, n.position, ledger.tree.path(n.position))), _h(ledger.tree.root()), reason: '$name ${n.position}');
      }
    }, skip: skip);
  }

  test('a block that is not the chain\'s changes nothing, and blocks come in order only', () {
    final ledger = ledgerOf('alice');
    for (final b in blocks.take(40)) {
      expect(ledger.addBlock(b['height'] as int, _b(b['header']), qrWireDecode(_b(b['served']))).ok, isTrue);
    }
    final notes = ledger.notes.map(_note).toList();
    final spendable = ledger.spendable;
    final root = _h(ledger.tree.root());
    final next = blocks[40];
    final served = qrWireDecode(_b(next['served'])) as Map<String, Object?>;
    // Another block's header: the body is not the one it names.
    final r = ledger.addBlock(41, _b(blocks[41]['header']), served);
    expect(r.ok, isFalse);
    expect(ledger.height, 40);
    expect(ledger.notes.map(_note).toList(), notes);
    expect(ledger.spendable, spendable);
    expect(_h(ledger.tree.root()), root);
    expect(() => ledger.addBlock(43, _b(blocks[42]['header']), served), throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'qr_ledger_height')));
    expect(ledger.addBlock(41, _b(next['header']), served).ok, isTrue);
  }, skip: skip);
}
