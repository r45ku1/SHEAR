// A wallet file of this wallet opened by an earlier one, by that one's own code. Run three times, with
// SHEAR_FILE_BACK a folder that starts empty and SHEAR_FILE_PART:
//   write   in this tree: makes a chain and a wallet on it, and saves its file;
//   old     in the tree of the earlier wallet (this file copied to the same place): opens it, reads on, saves it;
//   again   in this tree: opens what the earlier wallet left.
// Each part holds the SHE, the notes, the private codes, the shares and the payment on its way to the same figures.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_open_wallet.dart';
import 'package:shear_wallet/qr/qr_pay_code.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart' show qrMainPayCode;
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_sync.dart' show QrNodeAddress;
import 'package:shear_wallet/qr/qr_wire.dart';
import 'package:shear_wallet/shear_session.dart';
import 'package:shear_wallet/shear_shewall.dart' show openShewallBin, sealShewallBin;

import '../../test/support/qr_test_chain.dart';

const _pw = 'made-up-wallet-1';

class _FileNode implements QrWalletSource, QrWalletSubmitter {
  _FileNode(this.blocks);
  final List<({Uint8List header, Uint8List served})> blocks;
  int scans = 0;
  int _end(int from) => from + qrWalletRange - 1 < blocks.length ? from + qrWalletRange - 1 : blocks.length;
  @override
  Future<QrWalletStatus> hello() async => QrWalletStatus(blocks.length, qrWalletRange, testRegtest.genesis.timeMs);
  @override
  Future<List<Uint8List>> headers(int from) async => [for (var h = from; h <= _end(from); h++) blocks[h - 1].header];
  @override
  Future<List<QrWalletBlock>> scan(int from) async {
    scans += 1;
    return [for (var h = from; h <= _end(from); h++) QrWalletBlock(h, qrWireDecode(blocks[h - 1].served), null)];
  }

  @override
  Future<QrSubmitAnswer> submit(Map<String, Object?> item) async => const QrSubmitAnswer(true, null);
  @override
  void close([String reason = 'done']) {}
}

QrOpenWallet _open(ShearSession session, QrWalletSource node) => qrOpenWallet(
      seed: session.identity!.seedBytes,
      network: testRegtest,
      saved: session.qrState,
      nodes: () => [const QrNodeAddress('own', 30604, ownMachine: true)],
      save: (state) async {
        session.qrState = jsonDecode(jsonEncode(state)) as Map<String, dynamic>;
        await session.persist();
      },
      connect: (_) async => node,
      hash: (_) => null,
      nowMs: () => testNow,
      prove: testProve,
    );

Map<String, Object?> _figures(QrOpenWallet w) {
  final c = w.controller, l = c.sync.ledger;
  return {
    'height': l.height,
    'held': '${testHeld(l)}',
    'spendable': '${c.spendable}',
    'pending': '${c.pending}',
    'anchoring': '${c.anchoring}',
    'claimable': '${c.claimable}',
    'notes': [for (final n in l.notes) '${n.height}/${n.position} ${n.value} slot ${n.slot} spent ${n.spentAt}'],
    'codes': [for (final code in l.codes.list(w.keys)) '${code.slot}'],
    'shares': l.claimableShares.length,
    'on their way': c.handedTxs.length,
  };
}

Future<void> _toTip(QrOpenWallet w, int tip) async {
  for (var i = 0; i < 100 && (i == 0 || w.controller.phase != QrWalletPhase.atTip); i++) {
    if (i > 0) await Future<void>.delayed(const Duration(milliseconds: 20));
    await w.controller.round();
  }
  expect(w.controller.phase, QrWalletPhase.atTip);
  expect(w.controller.sync.ledger.height, tip);
}

// A password set in this tree, and a backup made in it, for the other tree to open: the key is worked out anew in both.
const _others = ['correct horse battery', '\u043f\u0430\u0440\u043e\u043b\u044c-\u043a\u043e\u0448\u0435\u043b\u044c\u043a\u0430', '\u94b1\u5305\u7684\u5bc6\u7801-12345', 'cafe\u0301-passe', 'smile\u{1F600}smile', '  lead and trail  '];

Future<void> _make(String dir, String part) async {
  for (final (i, pw) in _others.indexed) {
    final s = ShearSession(store: File('$dir/made-$part-$i/session.json')..parent.createSync());
    await s.loadOrCreate();
    await s.setPassword(pw);
    File('$dir/made-$part-$i/seed').writeAsBytesSync(s.identity!.seedBytes);
    File('$dir/made-$part-$i/backup').writeAsBytesSync(await sealShewallBin(s.identity!.seedBytes, pw));
  }
}

Future<void> _openMade(String dir, String by) async {
  for (final (i, pw) in _others.indexed) {
    final seed = File('$dir/made-$by-$i/seed').readAsBytesSync();
    expect(await openShewallBin(File('$dir/made-$by-$i/backup').readAsBytesSync(), pw), seed, reason: 'backup $i made by $by');
    await expectLater(openShewallBin(File('$dir/made-$by-$i/backup').readAsBytesSync(), '${pw}x'), throwsA(anything));
    final s = ShearSession(store: File('$dir/made-$by-$i/session.json'));
    await s.loadOrCreate();
    await expectLater(s.unlock('${pw}x'), throwsA(isA<FormatException>().having((e) => e.message, 'message', 'wrong_password')));
    expect((await s.unlock(pw)).seedBytes, seed, reason: 'wallet $i made by $by');
  }
}

void main() {
  final dir = Platform.environment['SHEAR_FILE_BACK']!, part = Platform.environment['SHEAR_FILE_PART']!;
  final chainFile = File('$dir/chain.json'), store = File('$dir/session.json');

  test('a wallet file goes back to an earlier wallet and forward again: $part', () async {
    final session = ShearSession(store: store);
    if (part != 'write') await _openMade(dir, part == 'old' ? 'write' : 'old');
    if (part != 'again') await _make(dir, part);
    await session.loadOrCreate();
    if (part == 'write') {
      await session.setPassword(_pw);
      final keys = QrWalletKeys.fromSeed(session.identity!.seedBytes);
      final payerKeys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x51);
      final chain = testChainWith(payerKeys, [for (var i = 0; i < 6; i++) testShe * BigInt.from(3)]);
      final node = TestNode(chain);
      final payer = testController(testSync(payerKeys), node);
      await payer.round();
      final w = _open(session, node);
      await _toTip(w, chain.height);
      // A private code, and three payments to it.
      final code = w.controller.sync.ledger.codes.make(w.keys, height: chain.height);
      await w.controller.codesChanged();
      for (var i = 0; i < 3; i++) {
        await payer.send(to: qrDecodePayCode(code.text), amount: testShe, fee: testLevy, book: testBook, prove: testProve);
      }
      node.mine();
      // Two shares of its own, credited.
      final mined = testShares(keys, 2, 0x33);
      await w.controller.importMinedShares(mined.text);
      chain.add(credits: [
        for (final cm in mined.cms) {'amount': testShe, 'commitment': cm},
      ]);
      chain.empty(chain.height + 40);
      await _toTip(w, chain.height);
      // And a payment that no block has yet.
      await w.controller.send(to: qrMainPayCode(payerKeys, addressIndex: 0), amount: testShe ~/ BigInt.two, fee: testLevy, book: testBook, prove: testProve);
      await w.controller.saveState();
      final figures = _figures(w);
      expect(figures['held'], '${testShe * BigInt.from(3)}', reason: 'control');
      expect([figures['codes'], figures['shares'], figures['on their way']], [
        ['1'],
        2,
        1,
      ], reason: 'control');
      final kept = (session.qrState!['snaps'] as Map).values.cast<Map>();
      expect(kept, isNotEmpty);
      expect(kept.where((s) => s.containsKey('notes')), isEmpty, reason: 'control: the file has the new form');
      chainFile.writeAsStringSync(jsonEncode({
        'figures': figures,
        'blocks': [
          for (final b in chain.blocks) [base64.encode(b.header), base64.encode(qrWireEncode((b.served! as Map).cast<String, Object?>()))],
        ],
      }));
      return;
    }
    await session.unlock(_pw);
    final saved = jsonDecode(chainFile.readAsStringSync()) as Map<String, dynamic>;
    final node = _FileNode([
      for (final b in (saved['blocks'] as List).cast<List>()) (header: base64.decode(b[0] as String), served: base64.decode(b[1] as String)),
    ]);
    final w = _open(session, node);
    // ignore: avoid_print
    print('$part: opened, started again: ${w.startedAgain}');
    await _toTip(w, node.blocks.length);
    // ignore: avoid_print
    print('$part: ${node.scans} reads of blocks; ${jsonEncode(_figures(w))}');
    expect(_figures(w), saved['figures']);
    await w.controller.saveState();
    final once = ShearSession(store: store);
    await once.loadOrCreate();
    await once.unlock(_pw);
    expect(once.qrState, isNotNull);
  }, timeout: const Timeout(Duration(minutes: 3)));
}
