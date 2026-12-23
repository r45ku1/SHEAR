// The public node list is one name, shear.digital on 443 (Owner decision, 22 Dec 2026). The list of
// v11.2.1 also had three names that do not resolve and never will. A wallet file of that version may name
// one of them: opened here the wallet follows shear.digital, does not dial or show the dead name again, and
// says so when no node answers. It never stands on SYNCING with no node to read from. A node the user typed
// is the user's own and is kept.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/qr/qr_add_node.dart' show qrPublicNodeChoices;
import 'package:shear_wallet/qr/qr_closest.dart' show qrPublicSentinelHosts, qrPublicSentinelPort;
import 'package:shear_wallet/qr/qr_keys.dart' show QrWalletKeys;
import 'package:shear_wallet/qr/qr_open_wallet.dart' show qrWalletNodes;
import 'package:shear_wallet/qr/qr_private_codes.dart' show QrPrivateCodes;
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_ffi.dart' show qrWalletOpenLibrary;
import 'package:shear_wallet/qr/qr_wallet_ledger.dart' show QrWalletLedger;
import 'package:shear_wallet/qr/qr_wallet_sync.dart' show QrNodeAddress, QrWalletSync;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';

import 'support/qr_test_chain.dart';

const _dead = ['p2pa.shear.digital:443', 'p2pb.shear.digital:443', 'p2pc.shear.digital:443'];
const _public = 'shear.digital:443';
const _own = 'mine.example:30604';

// What dialling a name that does not resolve gives.
const _noSuchName = SocketException('Failed host lookup', osError: OSError('No such host is known.', 11001));

void main() {
  setUpAll(() {
    expect(Platform.environment['SHEAR_QR_WALLET_LIB'], isNotNull,
        reason: 'SHEAR_QR_WALLET_LIB is not set: point it at the wallet native library. These cases do not skip without it.');
    qrWalletOpenLibrary();
  });

  // A wallet file on disk that names `nodes`, opened with its password.
  Future<ShearSession> openedFile(List<String> nodes) async {
    final dir = Directory.systemTemp.createTempSync('qr-public-node-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final store = File('${dir.path}/session.json');
    final before = ShearSession(store: store);
    await before.loadOrCreate();
    before
      ..identity = createIdentity(Uint8List.fromList(List<int>.filled(32, 7)))
      ..qrNodes = nodes;
    await before.setPassword('test-pass-1');
    final session = ShearSession(store: store);
    await session.unlock('test-pass-1');
    return session;
  }

  // The app's list for a wallet file that names `named`, on a public network, on a phone.
  List<QrNodeAddress> listOf(List<String> named) => qrWalletNodes(testRegtest,
      ownMachine: false, named: named, seeds: [for (final host in qrPublicSentinelHosts) QrNodeAddress(host, qrPublicSentinelPort)]);

  // The wallet as the app holds it, over `nodes`, of which the names in `up` answer.
  ({QrWalletController c, List<String> dials, Set<String> up, TestChain chain}) follow(int seed, List<QrNodeAddress> nodes, Set<String> up) {
    final keys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = seed);
    final chain = testChainWith(keys, [testShe]);
    final node = TestNode(chain);
    final dials = <String>[];
    final c = QrWalletController(
      // A hash that meets any work: the stand-in chain made none.
      sync: QrWalletSync(
          ledger: QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 0), book: testBook),
          genesis: testRegtest.genesis,
          hash: (_) => Uint8List(32)..[31] = 1,
          nowMs: () => testNow),
      nodes: () => nodes,
      connect: (a) async {
        dials.add('${a.host}:${a.port}');
        if (!up.contains(dials.last)) throw _noSuchName;
        return node;
      },
      save: (_) async {},
      hold: true,
    );
    addTearDown(c.dispose);
    return (c: c, dials: dials, up: up, chain: chain);
  }

  test('the one public node offered is shear.digital on 443, beside the user\'s own', () {
    expect(qrPublicSentinelHosts, ['shear.digital']);
    expect(qrPublicSentinelPort, 443);
    expect(qrPublicNodeChoices(), [_public, 'My own node']);
  });

  test('a wallet file that names a public node of the old list opens without it; a node the user typed is kept', () async {
    final session = await openedFile([_dead[0], _own, _dead[1], _dead[2], _public]);
    expect(session.qrNodes, [_own, _public]);
    // The same name on another port was never on the list: the user typed it.
    expect((await openedFile(const ['p2pa.shear.digital:30604'])).qrNodes, ['p2pa.shear.digital:30604']);
  });

  test('and so does a wallet file put back from a backup', () {
    final dir = Directory.systemTemp.createTempSync('qr-public-node-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final session = ShearSession(store: File('${dir.path}/session.json'))..applyFluxBackup({'v': 1, 'qrNodes': [_dead[0], _own]});
    expect(session.qrNodes, [_own]);
  });

  test('a wallet file that held p2pa is followed over shear.digital, and the dead name is never dialled', () async {
    final session = await openedFile([_dead[0]]);
    final w = follow(0x61, listOf(session.qrNodes), {_public});
    await w.c.round();
    expect(w.c.phase, QrWalletPhase.atTip);
    expect(w.c.node, const QrNodeAddress('shear.digital', 443));
    expect(w.dials.toSet(), {_public});
  });

  test('with no node answering, the wallet held on its node says so and not SYNCING, and is at the tip once one answers', () async {
    final w = follow(0x63, listOf(const []), <String>{});
    final seen = <QrWalletPhase>{};
    w.c.addListener(() => seen.add(w.c.phase));
    for (var i = 0; i < 3; i++) {
      await w.c.round();
      expect(w.c.phase, QrWalletPhase.noNode);
    }
    expect(seen, isNot(contains(QrWalletPhase.syncing)));
    expect(qrSpendableFigure(w.c), kQrSpendableNoNode);
    expect(qrLinkWord(w.c.phase), 'not connected');
    w.up.add(_public);
    await w.c.round();
    expect(w.c.phase, QrWalletPhase.atTip);
    expect(w.c.spendable, testShe);
  });

  test('a user\'s own node that does not resolve is still asked, and shear.digital is followed', () async {
    final w = follow(0x65, listOf(const ['gone.example:30604']), {_public});
    await w.c.round();
    expect(w.dials, contains('gone.example:30604'));
    expect(w.c.phase, QrWalletPhase.atTip);
    expect(w.c.node, const QrNodeAddress('shear.digital', 443));
  });

  test('a wallet at the tip whose node goes away keeps its figures through a short gap, then says that no node answers', () async {
    final w = follow(0x67, listOf(const []), {_public});
    await w.c.round();
    expect(w.c.phase, QrWalletPhase.atTip, reason: 'control');
    w.up.clear();
    // The front again: the link is hung up, and the node dialled anew.
    await w.c.resume();
    expect(w.c.phase, QrWalletPhase.atTip, reason: 'a short gap');
    for (var i = 0; i < 2; i++) {
      await w.c.round();
    }
    expect(w.c.phase, QrWalletPhase.noNode);
    w.up.add(_public);
    await w.c.round();
    expect(w.c.phase, QrWalletPhase.atTip);
  });

  testWidgets('the app opened on a file that names p2pa asks shear.digital alone, and says that no node answers', (tester) async {
    late ShearSession session;
    await tester.runAsync(() async => session = await openedFile([_dead[0]]));
    final asked = <String>[];
    await tester.binding.setSurfaceSize(const Size(1200, 2800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(ShearWalletApp(
      session: session,
      ledger: ShearLedger()..bindIdentity(session.identity!),
      startUnlocked: true,
      skipPoolSync: true,
      hostAndroid: true,
      newChain: true,
      qrConnect: (a) async {
        asked.add('${a.host}:${a.port}');
        throw _noSuchName;
      },
      qrHash: (_) => Uint8List(32),
      qrNowMs: () => BigInt.from(1),
    ));
    final spendable = find.byKey(const Key('qr-spendable'));
    String shown() => tester
        .widgetList<RichText>(find.descendant(of: spendable, matching: find.byType(RichText), matchRoot: true))
        .map((w) => w.text.toPlainText())
        .join();
    for (var i = 0; i < 100 && !(tester.any(spendable) && asked.isNotEmpty && shown() == kQrSpendableNoNode); i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
    expect(asked.toSet(), {_public});
    expect(shown(), kQrSpendableNoNode);
    expect(find.text('SYNCING'), findsNothing);
    expect(find.textContaining('p2pa'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pump();
  });
}
