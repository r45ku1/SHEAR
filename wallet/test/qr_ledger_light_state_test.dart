// A ledger's light state (QrLedgerSnapshot, C-1170): the state a wallet keeps every few blocks
// to go back to an earlier block of its own chain. It holds none of the lists that grow with the
// chain (the mining credits, the claim nullifiers seen) and none of the wallet's shares, only
// how long the two chain lists were. Going back to it gives exactly the ledger that read the
// chain up to that block, and it is refused by a ledger whose chain it is not an earlier block of.
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_block.dart';
import 'package:shear_wallet/qr/qr_claim_tx.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_networks.dart';
import 'package:shear_wallet/qr/qr_note_seal.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_tree.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';

Uint8List _header(Uint8List bodyRoot) {
  final header = Uint8List(qrHeaderLen);
  ByteData.sublistView(header).setUint32(0, qrHeaderVersion, Endian.little);
  header.setRange(52, 100, bodyRoot);
  return header;
}

String _hex(List<int> bytes) => bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

void _add(QrWalletLedger ledger, List<Object?> items, List<Map<String, Object>> credits, List<Uint8List> noteCms) {
  final empty = qrH('emptyLeaf', const <Uint8List>[]);
  final proofRoot = empty;
  final roots = qrTierRoots(items, null, proofRoot);
  final leaves = <Uint8List>[
    for (final credit in credits) qrClaimLeaf(credit['commitment'] as Uint8List, BigInt.from(credit['amount'] as int)),
  ];
  final template = <String, Object>{
    'coreRoot': roots.core,
    'deliveryRoot': roots.delivery,
    'proofRoot': roots.proof,
    'noteRoot': ledger.tree.rootWith(noteCms),
    'claimRoot': ledger.claimTree.rootWith(leaves),
    'lockRoot': QrNoteTree().root(),
    'dagRoot': empty,
    'nextRoot': empty,
    'seatRoot': empty,
    'items': BigInt.from(items.length),
    'nullifiers': BigInt.zero,
    'claimNullifiers': BigInt.from(items.whereType<Map>().where((item) => item['kind'] == qrKindClaim).length * qrClaimSlots),
    'bytes': BigInt.zero,
  };
  final coinbase = <String, Object>{'commitment': Uint8List(qrDigestLen), 'tier': 0, 'feeBps': 0};
  final served = <String, Object>{
    'coinbase': coinbase,
    'template': template,
    'body': <String, Object>{'items': items, 'proofRoot': proofRoot},
    'credits': credits,
  };
  final got = ledger.addBlock(ledger.height + 1, _header(qrBodyRootFrom(template, qrCoinbaseDigest(coinbase))), served);
  expect(got.ok, isTrue, reason: 'block ${ledger.height + 1} ${got.reason}');
}

void main() {
  final keys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 4);
  final cks = qrClaimKeySecret(keys.sk);
  final secret = Uint8List(32)..[0] = 9;
  final own = qrShareCommit(qrClaimKeyTag(cks), secret);
  final shareLine = '${jsonEncode({'s': _hex(secret), 'commitment': _hex(own), 'tier': 0, 'id': _hex(Uint8List(48)), 'height': 1})}\n';
  const amount = 50;
  final book = QrNetwork.regtest(genesisTimeMs: BigInt.from(1797574232000)).book;

  // Another miner's share: a commitment nobody here holds the secret of.
  Uint8List other(int chain, int height, int i) => Uint8List(48)
    ..[0] = chain
    ..[1] = height >> 8
    ..[2] = height & 255
    ..[3] = i
    ..[47] = 1;

  // The chain `chain`, read by `ledger` up to `tip`: `per` credits of other miners in every
  // block, this wallet's own share credited at block 8 and claimed at block 17 (so a claim
  // nullifier is seen there). Two chains differ in every credit.
  void read(QrWalletLedger ledger, int tip, {int chain = 1, int per = 3}) {
    final addr = keys.address(0);
    final blind = Uint8List(32)..[0] = 5;
    while (ledger.height < tip) {
      final height = ledger.height + 1;
      final credits = <Map<String, Object>>[
        for (var i = 0; i < per; i++) {'amount': 7 + i, 'commitment': other(chain, height, i)},
        if (height == 8) {'amount': amount, 'commitment': own},
      ];
      if (height == 17) {
        final to = qrDeliveryKeys(keys.seed, 0);
        final ct = qrSealNote(xPublic: to.xPublic, hqcPublic: to.hqcPublic, value: BigInt.from(amount), asset: qrSheAsset, d: addr.d, r: blind);
        to.wipe();
        final claim = qrBuildOpenClaim(
          anchor: Uint8List.fromList(ledger.claimTree.root()),
          shares: [QrClaimShare(cks: cks, secret: secret, amount: BigInt.from(amount))],
          addr: addr.addr,
          asset: qrSheAsset,
          fee: BigInt.zero,
          r: blind,
          ct: ct,
          book: book,
        );
        _add(ledger, <Object?>[
          {'kind': qrKindClaim, 'core': claim.core, 'cts': <Uint8List>[claim.ct]},
        ], credits, <Uint8List>[claim.cm]);
      } else {
        _add(ledger, <Object?>[], credits, <Uint8List>[]);
      }
    }
  }

  QrWalletLedger fresh({bool share = true}) {
    final l = QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 1));
    if (share) l.importMinedShares(shareLine);
    return l;
  }

  String whole(QrWalletLedger l) => jsonEncode(l.snapshot().toJson());
  Matcher refused(String reason) => throwsA(isA<QrError>().having((e) => e.reason, 'reason', reason));

  test('a light state holds the lengths of the chain lists and none of the lists', () {
    final l = fresh();
    read(l, 16);
    final at16 = l.snapshot(light: true);
    read(l, 40);
    expect(at16.light, isTrue);
    expect(l.snapshot().light, isFalse);
    final j = at16.toJson();
    expect(j.containsKey('credits'), isFalse);
    expect(j.containsKey('shares'), isFalse);
    expect(j.containsKey('claimNullifiers'), isFalse);
    expect(j['creditCount'], 16 * 3 + 1);
    expect(j['claimNullifierCount'], 0);
    final at40 = l.snapshot(light: true).toJson();
    expect(at40['creditCount'], 40 * 3 + 1);
    expect(at40['claimNullifierCount'], qrClaimSlots);
    // The wallet's share secret is in the wallet file's own state, and in no light state.
    expect(jsonEncode(j).contains(_hex(secret)), isFalse);
    expect(whole(l).contains(_hex(secret)), isTrue);
  });

  test('a light state does not grow with the chain\'s credits; the whole state does', () {
    final few = fresh(), many = fresh();
    read(few, 32, per: 1);
    read(many, 32, chain: 2, per: 40);
    final lightFew = jsonEncode(few.snapshot(light: true).toJson()).length;
    final lightMany = jsonEncode(many.snapshot(light: true).toJson()).length;
    expect(whole(many).length - whole(few).length, greaterThan(32 * 39 * 100));
    // The claim tree's own state is a few hashes more for a larger tree, and nothing else differs.
    expect(lightMany - lightFew, lessThan(2000));
  });

  test('going back to a light state gives exactly the ledger that read the chain up to that block', () {
    final l = fresh();
    read(l, 16);
    final at16 = l.snapshot(light: true);
    read(l, 32);
    final at32 = l.snapshot(light: true);
    read(l, 40);
    final tip = whole(l);
    // The share was claimed at block 17: nothing is claimable at the tip.
    expect(l.claimable, BigInt.zero);

    final ref32 = fresh()..let((r) => read(r, 32));
    l.restore(at32);
    expect(l.height, 32);
    expect(whole(l), whole(ref32));

    final ref16 = fresh()..let((r) => read(r, 16));
    l.restore(at16);
    expect(l.height, 16);
    expect(whole(l), whole(ref16));
    // At block 16 the anchor holds the credit and no claim has collected it yet.
    expect(l.claimable, BigInt.from(amount));
    expect(l.claimableShares.single.position, 7 * 3 + 3);

    // And it reads on from there to the same tip.
    read(l, 40);
    expect(whole(l), tip);
  });

  test('after going back the ledger reads another branch, and is that branch\'s ledger', () {
    final l = fresh();
    read(l, 16);
    final at16 = l.snapshot(light: true);
    read(l, 40);
    l.restore(at16);
    // Blocks 17 and up of another chain on the same first 16.
    final branch = fresh()..let((r) => read(r, 16));
    read(l, 36, chain: 2, per: 5);
    read(branch, 36, chain: 2, per: 5);
    expect(whole(l), whole(branch));
    expect(l.claimAnchorPaths([0])!.size, branch.claimAnchorPaths([0])!.size);
  });

  test('a light state goes through the wallet file\'s form', () {
    final l = fresh();
    read(l, 32);
    final text = jsonEncode(l.snapshot(light: true).toJson());
    read(l, 40);
    final back = QrLedgerSnapshot.fromJson(jsonDecode(text), keys);
    expect(back.light, isTrue);
    expect(jsonEncode(back.toJson()), text);
    l.restore(back);
    expect(whole(l), whole(fresh()..let((r) => read(r, 32))));
  });

  test('a share given to the wallet after a state was kept stays when the ledger goes back', () {
    final l = fresh(share: false);
    read(l, 16);
    final at16 = l.snapshot(light: true);
    read(l, 24);
    l.importMinedShares(shareLine);
    l.restore(at16);
    expect(l.shareSecret(own), isNotNull);
    expect(l.claimable, BigInt.from(amount));
  });

  test('a light state is refused by a ledger it is not an earlier block of, and nothing changes', () {
    final l = fresh();
    read(l, 32);
    final at32 = l.snapshot(light: true);

    // A ledger that has read nothing, and one that stopped below the state.
    final none = fresh();
    expect(none.holds(at32), isFalse);
    expect(() => none.restore(at32), refused('qr_ledger_snapshot'));
    expect(none.height, 0);
    final below = fresh()..let((r) => read(r, 24));
    final before = whole(below);
    expect(() => below.restore(at32), refused('qr_ledger_snapshot'));
    expect(whole(below), before);

    // A ledger of another chain, above the state: its credits up to block 32 are not as many.
    final elsewhere = fresh()..let((r) => read(r, 40, chain: 2, per: 5));
    final was = whole(elsewhere);
    expect(elsewhere.holds(at32), isFalse);
    expect(() => elsewhere.restore(at32), refused('qr_ledger_snapshot'));
    expect(whole(elsewhere), was);

    // Its own ledger, at or above the state, takes it; a whole state is taken by any ledger.
    expect(l.holds(at32), isTrue);
    read(l, 40);
    expect(l.holds(at32), isTrue);
    final wholeAt40 = l.snapshot();
    expect(none.holds(wholeAt40), isTrue);
    none.restore(wholeAt40);
    expect(whole(none), whole(l));
  });

  test('a whole state of an earlier block is made light by its own ledger, and by no other', () {
    final l = fresh();
    read(l, 16);
    final wholeAt16 = QrLedgerSnapshot.fromJson(jsonDecode(whole(l)), keys);
    final lightAt16 = jsonEncode(l.snapshot(light: true).toJson());
    read(l, 40);
    expect(jsonEncode(l.lightenOwn(wholeAt16).toJson()), lightAt16);
    // Another chain's ledger keeps it whole (it still restores, as any whole state does).
    final elsewhere = fresh()..let((r) => read(r, 40, chain: 2));
    expect(elsewhere.lightenOwn(wholeAt16).light, isFalse);
    // The same number of credits a block, but other credits: still not its own.
    expect(identical(elsewhere.lightenOwn(wholeAt16), wholeAt16), isTrue);
  });

  test('a light form that is not the form is refused', () {
    final l = fresh();
    read(l, 16);
    Map<String, dynamic> form() => jsonDecode(jsonEncode(l.snapshot(light: true).toJson())) as Map<String, dynamic>;
    expect(QrLedgerSnapshot.fromJson(form(), keys).light, isTrue);
    for (final change in <void Function(Map<String, dynamic>)>[
      (m) => m['creditCount'] = -1,
      (m) => m['creditCount'] = '49',
      (m) => m['creditCount'] = 1.5,
      (m) => m.remove('claimNullifierCount'),
      (m) => m['claimNullifierCount'] = -1,
      (m) => m['claimNullifierCount'] = null,
      (m) => m['credits'] = <Object?>[],
      (m) => m['shares'] = <Object?>[],
      (m) => m['claimNullifiers'] = <Object?>[],
    ]) {
      final m = form();
      change(m);
      expect(() => QrLedgerSnapshot.fromJson(m, keys), refused('qr_state_shape'), reason: jsonEncode(m).substring(0, 60));
    }
    // A whole form with a length of the light form in it is neither.
    final wholeForm = jsonDecode(whole(l)) as Map<String, dynamic>..['claimNullifierCount'] = 0;
    expect(() => QrLedgerSnapshot.fromJson(wholeForm, keys), refused('qr_state_shape'));
  });
}

extension<T> on T {
  void let(void Function(T it) f) => f(this);
}
