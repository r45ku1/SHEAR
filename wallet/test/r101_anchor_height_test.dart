import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_fs1.dart';
import 'package:shear_wallet/shear_ledger.dart';

import 'support/sealed_book.dart';

/// Spec of crypto/admit_v3.js walletAnchor, written out so this test does not
/// call the function to learn its own expected height.
int _specAnchor(int inclusionHeight) {
  const quantum = 8;
  const confirmations = 9;
  if (inclusionHeight < 1) return -1;
  if (inclusionHeight - confirmations < quantum) return -1;
  return ((inclusionHeight - confirmations) ~/ quantum) * quantum;
}

void main() {
  test('anchor quantum and confirmations stay the pinned admit window', () {
    expect(kFs1AnchorQuantum, 8);
    expect(kFs1AnchorConfirmations, 9);
  });

  test('two private views at one public tip do not publish different anchors', () {
    const tip = 33;
    final shared = _specAnchor(tip);
    expect(shared, 24);
    expect(fs1WalletAnchor(tip), shared);

    // Newest public row holds only the first 10 leaves. An older in-window
    // row holds a later leaf. Spending that later leaf is the fingerprint.
    final fresh = fs1AnchorsOf([
      {'height': 24, 'n': 10},
      {'height': 16, 'n': 40},
    ]);
    final early = pickFs1Anchor(fresh, 3, tip);
    final late = pickFs1Anchor(fresh, 20, tip);
    final stale = fs1AnchorsOf([
      {'height': 16, 'n': 40},
      {'height': 8, 'n': 40},
    ]);
    final behind = pickFs1Anchor(stale, 3, tip);
    // ignore: avoid_print
    print('EARLY ${early?.height} LATE ${late?.height} STALE ${behind?.height} SHARED $shared');

    expect(early?.height, shared, reason: 'early leaf');
    expect(late, isNull, reason: 'LATE ${late?.height} must not fall back');
    expect(behind, isNull, reason: 'STALE ${behind?.height} must not fall back');

    final wide = fs1AnchorsOf([
      {'height': 24, 'n': 30},
      {'height': 16, 'n': 12},
    ]);
    final low = pickFs1Anchor(wide, 4, tip);
    final high = pickFs1Anchor(wide, 20, tip);
    expect(low?.height, shared);
    expect(high?.height, shared);
    expect(low?.height, high?.height);
  });

  test('a second tip names its own shared anchor, still not the note index', () {
    const tip = 41;
    final shared = _specAnchor(tip);
    expect(shared, 32);
    expect(fs1WalletAnchor(tip), shared);
    final rows = fs1AnchorsOf([
      {'height': 32, 'n': 15},
      {'height': 24, 'n': 50},
    ]);
    final covered = pickFs1Anchor(rows, 3, tip);
    final young = pickFs1Anchor(rows, 40, tip);
    expect(covered?.height, shared);
    expect(young, isNull, reason: 'YOUNG ${young?.height}');
    // The height the node already accepts at this inclusion height.
    const window = 64;
    final newest = tip - kFs1AnchorConfirmations;
    final oldest = newest - window;
    expect(shared % kFs1AnchorQuantum, 0);
    expect(shared >= oldest && shared <= newest, isTrue);
    expect(shared + kFs1AnchorQuantum <= newest, isFalse);
  });

  test('a stale wallet tip does not move the anchor off the public fluxset tip', () {
    const publicSealed = 40;
    final fresh = fs1SendInclusion(publicSealed: publicSealed, walletTip: 17);
    final stale = fs1SendInclusion(publicSealed: publicSealed, walletTip: 90);
    expect(fresh, stale);
    expect(fresh, publicSealed + 1);
    final shared = _specAnchor(fresh);
    final rows = fs1AnchorsOf([
      {'height': shared, 'n': 20},
      {'height': shared - 8, 'n': 40},
    ]);
    final low = pickFs1Anchor(rows, 2, fresh);
    final high = pickFs1Anchor(rows, 12, stale);
    expect(low?.height, shared);
    expect(high?.height, low?.height);
  });

  test('a note set mined at 1 and read at tip 16 serves the shared anchor', () async {
    final pool = SealedNotePool();
    addTearDown(pool.close);
    final ledger = ShearLedger(pool: pool);
    pool.addLive(<String, dynamic>{
      'admitPub': Uint8List(32),
      'commit': Uint8List(32)..[0] = 1,
    }, 1);
    ledger.noteLiveHeight(16);
    pool.follow = ledger;
    final live = await pool.fluxset();
    final rawTip = live['height'];
    final inclusion = fs1SendInclusion(
      publicSealed: rawTip is num ? rawTip.toInt() : null,
      walletTip: ledger.tipHeight,
    );
    final anchor = pickFs1Anchor(fs1AnchorsOf(live['anchors']), 0, inclusion);
    expect(inclusion, 17);
    expect(anchor?.height, 8, reason: 'mine height must not be the public anchor');
  });
}
