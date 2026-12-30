// The share pickup in Flux (Owner ruling C-1174): the wallet gives its pickup key to the miner
// as text or a file, and picks its shares up from the pool by itself while it is open, only
// once the user has said yes to asking the pool and only for its own worker tag.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_miner_stats.dart';
import 'package:shear_wallet/qr/qr_note_seal.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_share_pickup.dart';
import 'package:shear_wallet/qr/qr_share_pickup_box.dart';
import 'package:shear_wallet/qr/qr_share_pickup_flux.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';

import 'qr_pickup_fakes.dart';

void main() {
  final skip = Platform.environment['SHEAR_QR_WALLET_LIB'] == null ? 'needs the wallet native library (SHEAR_QR_WALLET_LIB)' : null;
  const pool = 'https://pool.example';
  const tag = 'rig-01';
  final seed = pickupFill(32, 7);

  late QrWalletKeys keys;
  late QrDeliveryKeys pickupKeys;
  late Uint8List claimTag;
  late QrWalletLedger ledger;
  late Map<String, QrPickupCursor> cursors;
  late int imports;
  Future<void> Function(String text)? importFault;
  final made = <QrSharePickup>[];
  setUp(() {
    if (skip != null) return;
    keys = QrWalletKeys.fromSeed(seed);
    pickupKeys = qrPickupKeys(seed);
    claimTag = qrClaimKeyTag(qrClaimKeySecret(keys.sk));
    ledger = QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 1));
    cursors = {};
    imports = 0;
    importFault = null;
  });
  tearDown(() {
    for (final p in made) {
      p.dispose();
    }
    made.clear();
  });

  QrSharePickup make(PickupBox box, {Duration every = const Duration(hours: 1), Future<QrMinerStatsAnswer> Function(Uri uri)? fetch}) {
    final p = QrSharePickup(
      keys: keys,
      import: (text) async {
        if (importFault != null) await importFault!(text);
        imports += 1;
        ledger.importMinedShares(text);
      },
      loadCursor: (name) => cursors[name],
      saveCursor: (name, c) async => cursors[name] = c,
      fetch: fetch ?? box.fetch,
      every: every,
    );
    made.add(p);
    return p;
  }

  Future<void> until(bool Function() done) async {
    for (var i = 0; i < 500 && !done(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(done(), isTrue, reason: 'waited 5 s');
  }

  Future<void> quiet() => Future<void>.delayed(const Duration(milliseconds: 80));
  bool held(Uint8List secret) => ledger.shareSecret(qrShareCommit(claimTag, secret)) != null;

  test('the key the wallet gives the miner is the pickup key\'s public halves, and no other key', () {
    final p = make(PickupBox('00000000000000d0'));
    expect(p.keyText, qrPickupKeyText(pickupKeys));
    final decoded = qrDecodePickupKey(p.keyText);
    expect(decoded.xPublic, pickupKeys.xPublic);
    expect(decoded.hqcPublic, pickupKeys.hqcPublic);
    expect(p.keyText.startsWith('shp1'), isTrue);
    expect(kQrPickupKeyFileName, 'pickup-key.txt');
  }, skip: skip);

  test('nothing is asked without a worker tag, a pool, a pool URL, or the user\'s yes', () async {
    final box = PickupBox('00000000000000d1');
    await box.take(PickupMiner(claimTag, pickupKeys, 1), 1);
    final p = make(box);
    expect(p.note, kQrPickupNoTag);
    for (final (workerTag, poolAddress, consent, note) in [
      ('', pool, true, kQrPickupNoTag),
      (tag, '', true, kQrMinerStatsNoPool),
      (tag, 'http://pool.example', true, kQrMinerStatsBadPool),
      ('shear1notatag', pool, true, kQrMinerStatsBadPool),
      (tag, pool, false, kQrPickupConsent),
    ]) {
      p.aim(workerTag: workerTag, poolAddress: poolAddress, consent: consent);
      await quiet();
      await p.read();
      expect(p.note, note, reason: '$workerTag $poolAddress $consent');
      expect(box.asked, isEmpty, reason: '$workerTag $poolAddress $consent');
    }
    expect(imports, 0);
  }, skip: skip);

  test('with one save for both, a page with shares is taken with its place, and a page with none moves the place alone', () async {
    final box = PickupBox('00000000000000e1');
    final miner = PickupMiner(claimTag, pickupKeys, 2);
    await box.take(miner, 2);
    final did = <String>[];
    QrPickupCursor? at;
    Object? fault = StateError('disk');
    final p = QrSharePickup(
      keys: keys,
      import: (_) async => did.add('import'),
      importPage: (text, name, c) async {
        if (fault != null) throw fault!;
        did.add('both ${c.next}');
        ledger.importMinedShares(text);
        at = c;
      },
      loadCursor: (_) => at,
      saveCursor: (_, c) async {
        did.add('place ${c.next}');
        at = c;
      },
      fetch: box.fetch,
      every: const Duration(hours: 1),
    );
    made.add(p);
    p.aim(workerTag: tag, poolAddress: pool, consent: true);
    await until(() => p.note == kQrPickupNotKept);
    expect(at, isNull, reason: 'a save that fails moves nothing');
    expect(p.picked, 0);
    fault = null;
    await p.read();
    expect(did, ['both 2']);
    expect(miner.secrets.every(held), isTrue);
    // Receipts of another wallet: none is taken, and the place moves past them.
    final other = QrWalletKeys.fromSeed(pickupFill(32, 9));
    await box.take(PickupMiner(qrClaimKeyTag(qrClaimKeySecret(other.sk)), qrPickupKeys(other.seed), 3), 1);
    await p.read();
    expect(did, ['both 2', 'place 3']);
  }, skip: skip);

  test('with the yes given the shares are picked up by themselves, the cursor is kept under the pool and tag, and it is said', () async {
    final box = PickupBox('00000000000000d2');
    final miner = PickupMiner(claimTag, pickupKeys, 2);
    await box.take(miner, 2);
    final p = make(box);
    var told = 0;
    p.addListener(() => told += 1);
    p.aim(workerTag: tag, poolAddress: pool, consent: true);
    expect(p.note, kQrPickupLooking);
    await until(() => p.picked == 2);
    expect(p.note, 'Picked up 2 shares from the pool.');
    expect(miner.secrets.every(held), isTrue);
    expect(cursors.keys.single, qrPickupCursorName(pool, tag));
    expect(cursors.values.single.next, 2);
    expect(told, greaterThan(0));
    expect(box.asked.first.toString(), 'https://pool.example/api/miner/rig-01/receipts?after=0');

    // The same three again is nothing new: no second question.
    final asked = box.asked.length;
    p.aim(workerTag: tag, poolAddress: pool, consent: true);
    await quiet();
    expect(box.asked.length, asked);

    // One more share: the next look asks after 2 and picks it up.
    await box.take(miner, 1);
    await p.read();
    expect(p.picked, 3);
    expect(p.note, 'Picked up 3 shares from the pool.');
    expect(box.asked.last.queryParameters, {'after': '2'});
    expect(qrPickupGotNote(1), 'Picked up 1 share from the pool.');
  }, skip: skip);

  test('the wallet looks again on its cadence without being asked', () async {
    final box = PickupBox('00000000000000d3');
    final miner = PickupMiner(claimTag, pickupKeys, 3);
    final p = make(box, every: const Duration(milliseconds: 60));
    p.aim(workerTag: tag, poolAddress: pool, consent: true);
    await until(() => p.note == kQrPickupNone);
    await box.take(miner, 1);
    await until(() => p.picked == 1);
    expect(held(miner.secrets.single), isTrue);
  }, skip: skip);

  test('another worker tag or pool has its own cursor and is read from its start', () async {
    final box = PickupBox('00000000000000d4');
    await box.take(PickupMiner(claimTag, pickupKeys, 4), 2);
    final p = make(box);
    p.aim(workerTag: tag, poolAddress: pool, consent: true);
    await until(() => p.picked == 2);
    box.asked.clear();
    p.aim(workerTag: 'rig-02', poolAddress: pool, consent: true);
    await until(() => box.asked.isNotEmpty && p.note != kQrPickupLooking);
    expect(box.asked.first.toString(), 'https://pool.example/api/miner/rig-02/receipts?after=0');
    expect(cursors.keys.toSet(), {qrPickupCursorName(pool, tag), qrPickupCursorName(pool, 'rig-02')});
  }, skip: skip);

  test('a pool that does not answer, or answers out of form, is said; nothing is imported; the next look picks up', () async {
    final box = PickupBox('00000000000000d5')..status = 503;
    final miner = PickupMiner(claimTag, pickupKeys, 5);
    await box.take(miner, 1);
    final p = make(box);
    p.aim(workerTag: tag, poolAddress: pool, consent: true);
    await until(() => p.note == kQrMinerStatsNoPoolAnswer);
    expect(imports, 0);
    expect(cursors, isEmpty);

    // A pool with no pickup (an older pool, or another pool's software) answers 404.
    box.status = 404;
    await p.read();
    expect(p.note, kQrPickupUnsupported);
    expect(kQrPickupUnsupported, 'This pool does not keep shares for pickup. Bring in your miner\'s shares file with Import mined shares.');
    expect(imports, 0);

    box
      ..status = 200
      ..change = (a) => a..['next'] = 99;
    await p.read();
    expect(p.note, kQrPickupBadAnswer);
    expect(imports, 0);
    expect(cursors, isEmpty);

    box.change = null;
    await p.read();
    expect(p.picked, 1);
    expect(held(miner.secrets.single), isTrue);
  }, skip: skip);

  test('shares the wallet could not save are not counted and the cursor stays; the next look brings them', () async {
    final box = PickupBox('00000000000000d6');
    final miner = PickupMiner(claimTag, pickupKeys, 6);
    await box.take(miner, 2);
    final p = make(box);
    importFault = (_) async => throw const FileSystemException('disk');
    p.aim(workerTag: tag, poolAddress: pool, consent: true);
    await until(() => p.note == kQrPickupNotKept);
    expect(p.picked, 0);
    expect(cursors, isEmpty);
    importFault = null;
    await p.read();
    expect(p.picked, 2);
    expect(cursors.values.single.next, 2);
    expect(miner.secrets.every(held), isTrue);
  }, skip: skip);

  test('receipts the pool dropped unread are said, until what is asked changes', () async {
    final box = PickupBox('00000000000000d7', ring: 2);
    await box.take(PickupMiner(claimTag, pickupKeys, 7), 5);
    final p = make(box);
    p.aim(workerTag: tag, poolAddress: pool, consent: true);
    await until(() => p.picked == 2);
    expect(p.dropped, isTrue);
    await p.read();
    expect(p.dropped, isTrue, reason: 'still said after a look that found nothing new');
    p.aim(workerTag: 'rig-02', poolAddress: pool, consent: false);
    expect(p.dropped, isFalse);
  }, skip: skip);

  test('a look that began under another worker tag does not write its cursor over the one now asked', () async {
    final box = PickupBox('00000000000000d9');
    final miner = PickupMiner(claimTag, pickupKeys, 9);
    await box.take(miner, 2);
    final gate = Completer<void>();
    final p = make(box, fetch: (uri) async {
      if (uri.path.contains('/rig-01/')) await gate.future;
      return box.fetch(uri);
    });
    p.aim(workerTag: tag, poolAddress: pool, consent: true);
    await until(() => box.asked.isEmpty == false || gate.isCompleted == false);
    await quiet();
    // The user sets another worker tag while the first look is still waiting for the pool.
    p.aim(workerTag: 'rig-02', poolAddress: pool, consent: true);
    gate.complete();
    await quiet();
    expect(cursors.containsKey(qrPickupCursorName(pool, tag)), isFalse, reason: 'the earlier look kept no cursor');
    // The shares it opened are this wallet's all the same, and are kept.
    expect(miner.secrets.every(held), isTrue);
    await p.read();
    expect(cursors.keys.single, qrPickupCursorName(pool, 'rig-02'));
  }, skip: skip);

  test('closing the wallet wipes the pickup key\'s secret halves, and the key text stays what it was', () async {
    final box = PickupBox('00000000000000da');
    final p = QrSharePickup(keys: keys, import: (_) async {}, loadCursor: (_) => null, saveCursor: (_, _) async {}, fetch: box.fetch);
    final text = qrPickupKeyText(pickupKeys);
    final held = p.pickupKeys;
    expect(held.xSecret.any((b) => b != 0) && held.hqcSecret.any((b) => b != 0), isTrue);
    p.dispose();
    expect(held.xSecret.every((b) => b == 0), isTrue);
    expect(held.hqcSecret.every((b) => b == 0), isTrue);
    expect(p.keyText, text, reason: 'the public halves, made when the wallet was opened');
  }, skip: skip);

  test('a look in flight when the wallet closes imports nothing, keeps no cursor, and the key is wiped when it ends', () async {
    final box = PickupBox('00000000000000db');
    final miner = PickupMiner(claimTag, pickupKeys, 10);
    await box.take(miner, 2);
    final gate = Completer<void>();
    var kept = 0;
    final saves = <String>[];
    final p = QrSharePickup(
      keys: keys,
      import: (_) async => kept += 1,
      loadCursor: (_) => null,
      saveCursor: (name, _) async => saves.add(name),
      fetch: (uri) async {
        await gate.future;
        return box.fetch(uri);
      },
    );
    final held = p.pickupKeys;
    p.aim(workerTag: tag, poolAddress: pool, consent: true);
    await quiet();
    p.dispose();
    gate.complete();
    await quiet();
    expect(kept, 0, reason: 'nothing goes into a wallet that was closed');
    expect(saves, isEmpty);
    expect(held.xSecret.every((b) => b == 0) && held.hqcSecret.every((b) => b == 0), isTrue);
  }, skip: skip);

  test('once the wallet is closed nothing more is asked', () async {
    final box = PickupBox('00000000000000d8');
    final p = QrSharePickup(keys: keys, import: (_) async {}, loadCursor: (_) => null, saveCursor: (_, _) async {}, fetch: box.fetch, every: const Duration(milliseconds: 30));
    p.aim(workerTag: tag, poolAddress: pool, consent: true);
    await until(() => box.asked.isNotEmpty);
    p.dispose();
    await quiet();
    final asked = box.asked.length;
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(box.asked.length, asked);
  }, skip: skip);

  group('the Flux section', () {
    Future<String?> Function()? lastCopied;
    void clipboard(WidgetTester tester) {
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (MethodCall call) async {
        if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String?;
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      lastCopied = () async => copied;
    }

    Widget host(Widget child) => MaterialApp(home: Scaffold(body: SingleChildScrollView(child: child)));

    testWidgets('with no wallet open the two buttons are off', (tester) async {
      await tester.pumpWidget(host(const QrPickupSection(pickup: null)));
      expect(tester.widget<OutlinedButton>(find.byKey(const Key('qr-pickup-key-copy'))).onPressed, isNull);
      expect(tester.widget<OutlinedButton>(find.byKey(const Key('qr-pickup-key-save'))).onPressed, isNull);
      expect(find.text('Pickup key'), findsOneWidget);
      expect(find.text(kQrPickupAbout), findsOneWidget);
    });

    testWidgets('Copy puts the whole pickup key on the clipboard; Save hands it to the file save; where the pickup stands is shown', (tester) async {
      clipboard(tester);
      final p = make(PickupBox('00000000000000d9'));
      final saved = <String>[];
      var saves = true;
      await tester.pumpWidget(host(QrPickupSection(
        pickup: p,
        saveKeyFile: (text) async {
          saved.add(text);
          return saves;
        },
      )));
      expect(find.byKey(const Key('qr-pickup-note')), findsOneWidget);
      expect(tester.widget<Text>(find.byKey(const Key('qr-pickup-note'))).data, kQrPickupNoTag);
      expect(find.textContaining('shp1'), findsNothing, reason: 'the long key is copied or saved, not printed');

      await tester.tap(find.byKey(const Key('qr-pickup-key-copy')));
      await tester.pump();
      expect(await lastCopied!(), p.keyText);
      expect(tester.widget<Text>(find.byKey(const Key('qr-pickup-key-done'))).data, 'Copied');

      await tester.tap(find.byKey(const Key('qr-pickup-key-save')));
      await tester.pump();
      await tester.pump();
      expect(saved, [p.keyText]);
      expect(tester.widget<Text>(find.byKey(const Key('qr-pickup-key-done'))).data, 'Saved as pickup-key.txt');

      saves = false;
      await tester.tap(find.byKey(const Key('qr-pickup-key-save')));
      await tester.pump();
      await tester.pump();
      expect(tester.widget<Text>(find.byKey(const Key('qr-pickup-key-done'))).data, 'Not saved');

      // What the pickup says is what is shown.
      p.aim(workerTag: tag, poolAddress: pool, consent: false);
      await tester.pump();
      await tester.pump();
      expect(tester.widget<Text>(find.byKey(const Key('qr-pickup-note'))).data, kQrPickupConsent);
      expect(find.byKey(const Key('qr-pickup-dropped')), findsNothing);
    }, skip: skip != null);
  });
}
