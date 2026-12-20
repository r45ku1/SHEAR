// The genesis allocation is one note built by rule from the pay code the network was given
// (crypto/qr/block.js genesisAllocation). Genesis names no transaction, so no block body ever
// delivers that note: its holder knows it only by building the same note from its own pay code
// and finding the commitment the network pins. The wallet does that when it opens and when it
// resumes, and holds the note at height 0, position 0 (C-1237). Held to the chain library by
// crypto/vectors/qr_genesis_note.json.
import "dart:convert";
import "dart:io";
import "dart:typed_data";

import "package:flutter_test/flutter_test.dart";
import "package:shear_wallet/qr/qr_keys.dart";
import "package:shear_wallet/qr/qr_block.dart";
import "package:shear_wallet/qr/qr_networks.dart";
import "package:shear_wallet/qr/qr_private_codes.dart";
import "package:shear_wallet/qr/qr_suite.dart";
import "package:shear_wallet/qr/qr_wallet_ledger.dart";
import "package:shear_wallet/qr/qr_wallet_sync.dart";

void main() {
  final v = jsonDecode(File("../crypto/vectors/qr_genesis_note.json").readAsStringSync()) as Map<String, dynamic>;
  final cases = (v["cases"] as List).cast<Map<String, dynamic>>();
  final testnetValue = BigInt.parse((v["testnet"] as Map)["value"] as String);

  QrWalletKeys keysOf(Map<String, dynamic> c) => QrWalletKeys.fromSeed(qrHexBytes(c["seed"], 32));

  test("the allocation a wallet looks for is the chain's: 144,000 SHE on testnet, none on mainnet or a developer chain", () {
    expect(qrGenesisAllocation("shear-testnet-q1"), testnetValue);
    expect(testnetValue, BigInt.from(144000) * BigInt.from(100000000000));
    expect(qrGenesisAllocation("shear-mainnet-q1"), isNull);
    expect(qrGenesisAllocation("shear-regtest-q1"), isNull);
    expect(QrNetwork.public("testnet").genesisValue, testnetValue);
    expect(QrNetwork.regtest(genesisTimeMs: BigInt.one).genesisValue, isNull);
  });

  test("a wallet rebuilds the genesis note of its own pay code exactly as the chain does", () {
    for (final c in cases) {
      final keys = keysOf(c);
      final own = qrOwnGenesisNote(keys, qrHexBytes(c["cm"], 48), testnetValue);
      expect(own, isNotNull, reason: "slot ${c["slot"]}");
      expect(own!.height, 0);
      expect(own.position, 0);
      expect(own.slot, c["slot"]);
      expect(own.value, BigInt.parse(c["value"] as String));
      expect(qrHexOf(own.cm), c["cm"]);
      expect(qrHexOf(own.rho), c["rho"]);
      expect(qrHexOf(own.r), c["r"]);
      expect(qrHexOf(own.nf), c["nf"]);
      expect(qrHexOf(own.d), c["d"]);
      expect(qrSameBytes(own.asset, qrSheAsset), isTrue);
      expect(own.memo, isEmpty);
    }
  });

  test("a note of another wallet, another value or no allocation is not taken", () {
    final a = cases[0], b = cases[1];
    expect(qrOwnGenesisNote(keysOf(a), qrHexBytes(b["cm"], 48), testnetValue), isNull, reason: "another wallet's code");
    expect(qrOwnGenesisNote(keysOf(a), qrHexBytes(a["cm"], 48), testnetValue + BigInt.one), isNull, reason: "another value");
    expect(qrOwnGenesisNote(keysOf(a), qrHexBytes(a["cm"], 48), null), isNull, reason: "a network with no allocation");
    expect(qrOwnGenesisNote(keysOf(a), qrHexBytes(a["cm"], 48), BigInt.zero), isNull);
  });

  test("the holder's ledger opens with the note at height 0, position 0; another wallet's with none", () {
    final c = cases[0];
    final cm = qrHexBytes(c["cm"], 48);
    final holder = QrWalletLedger(keys: keysOf(c), codes: QrPrivateCodes.fresh(birth: 0), genesisNote: cm, genesisValue: testnetValue);
    expect(holder.notes, hasLength(1));
    expect(holder.notes.single.position, 0);
    expect(holder.notes.single.height, 0);
    expect(holder.notes.single.spentAt, isNull);
    // No anchor is allowed before block 9, so nothing is Spendable at genesis; the note is
    // counted as unspent SHE on its way to an anchor, not lost.
    expect(holder.spendable, BigInt.zero);
    expect(holder.anchoring + holder.pending, testnetValue);

    final other = QrWalletLedger(keys: keysOf(cases[1]), codes: QrPrivateCodes.fresh(birth: 0), genesisNote: cm, genesisValue: testnetValue);
    expect(other.notes, isEmpty);
    expect(other.anchoring + other.pending, BigInt.zero);
    // Mainnet and the developer chain give no value: the ledger is as before.
    final none = QrWalletLedger(keys: keysOf(c), codes: QrPrivateCodes.fresh(birth: 0), genesisNote: cm);
    expect(none.notes, isEmpty);
  });

  test("the note survives the wallet file: a saved state holds it and reads back", () {
    final c = cases[0];
    final keys = keysOf(c);
    final cm = qrHexBytes(c["cm"], 48);
    final ledger = QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 0), genesisNote: cm, genesisValue: testnetValue);
    final json = jsonDecode(jsonEncode(ledger.snapshot().toJson()));
    final back = QrLedgerSnapshot.fromJson(json, keys);
    final again = QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 0))..restore(back);
    expect(again.notes, hasLength(1));
    expect(again.notes.single.height, 0);
    expect(qrHexOf(again.notes.single.cm), c["cm"]);
    // A state may hold a note at height 0 only at position 0.
    final bent = jsonDecode(jsonEncode(ledger.snapshot().toJson())) as Map<String, dynamic>;
    ((bent["notes"] as List).single as Map)["position"] = 1;
    expect(() => QrLedgerSnapshot.fromJson(bent, keys), throwsA(isA<QrError>()));
  });

  test("a wallet file written before the wallet knew the note is refused, so the chain is read again", () {
    final c = cases[0];
    final keys = keysOf(c);
    final cm = qrHexBytes(c["cm"], 48);
    final genesis = QrNetwork.public("testnet").genesis;
    Uint8List? noHash(Uint8List _) => null;
    QrWalletSync fresh({required bool knows}) => QrWalletSync(
          ledger: QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 0), genesisNote: cm, genesisValue: knows ? testnetValue : null),
          genesis: genesis,
          hash: noHash,
          nowMs: () => BigInt.zero,
        );
    final old = jsonDecode(jsonEncode(fresh(knows: false).toJson())) as Map<String, dynamic>;
    final now = jsonDecode(jsonEncode(fresh(knows: true).toJson())) as Map<String, dynamic>;
    QrWalletSync resume(Map<String, dynamic> j) =>
        QrWalletSync.resume(j, keys: keys, genesis: genesis, hash: noHash, nowMs: () => BigInt.zero, genesisNote: cm, genesisValue: testnetValue);
    expect(() => resume(old), throwsA(isA<QrError>().having((e) => e.reason, "reason", "qr_state_genesis")));
    expect(resume(now).ledger.notes, hasLength(1));
    // A wallet that does not hold the note resumes its file as before.
    final otherKeys = keysOf(cases[1]);
    final otherFile = jsonDecode(jsonEncode(QrWalletSync(
      ledger: QrWalletLedger(keys: otherKeys, codes: QrPrivateCodes.fresh(birth: 0), genesisNote: cm, genesisValue: testnetValue),
      genesis: genesis,
      hash: noHash,
      nowMs: () => BigInt.zero,
    ).toJson())) as Map<String, dynamic>;
    final other = QrWalletSync.resume(otherFile, keys: otherKeys, genesis: genesis, hash: noHash, nowMs: () => BigInt.zero, genesisNote: cm, genesisValue: testnetValue);
    expect(other.ledger.notes, isEmpty);
  });

  test("the wallet opens with what its network gives: note and value both reach the ledger and the resume", () {
    final src = File("lib/qr/qr_open_wallet.dart").readAsStringSync();
    expect(RegExp(r"genesisNote: network\.genesisNote").allMatches(src).length, 2);
    expect(RegExp(r"genesisValue: network\.genesisValue").allMatches(src).length, 2);
  });
}
