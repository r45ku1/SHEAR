// What a wallet file may say, and what a wallet keeps when its file is not taken. A file never
// makes a figure the chain does not prove (C-519): a note is in it once; a note at height 0 is
// the genesis note its network pins and no other; the size of the anchor the next send needs is
// there. And when the holder of the genesis note opens a file written before the wallet knew
// that note, the chain is read again, but what only the file knows is kept: the private codes
// the user made and the mined shares brought in by hand.
import "dart:convert";
import "dart:io";
import "dart:typed_data";

import "package:flutter_test/flutter_test.dart";
import "package:shear_wallet/qr/qr_keys.dart";
import "package:shear_wallet/qr/qr_networks.dart";
import "package:shear_wallet/qr/qr_open_wallet.dart";
import "package:shear_wallet/qr/qr_lock_book.dart";
import "package:shear_wallet/qr/qr_private_codes.dart";
import "package:shear_wallet/qr/qr_reserve.dart";
import "package:shear_wallet/qr/qr_suite.dart";
import "package:shear_wallet/qr/qr_wallet_ledger.dart";
import "package:shear_wallet/qr/qr_wallet_sync.dart";

Matcher _refused(String reason) => throwsA(isA<QrError>().having((e) => e.reason, "reason", reason));
Map<String, dynamic> _copy(Object j) => jsonDecode(jsonEncode(j)) as Map<String, dynamic>;

void main() {
  final v = jsonDecode(File("../crypto/vectors/qr_genesis_note.json").readAsStringSync()) as Map<String, dynamic>;
  final cases = (v["cases"] as List).cast<Map<String, dynamic>>();
  final value = BigInt.parse((v["testnet"] as Map)["value"] as String);
  final keys = QrWalletKeys.fromSeed(qrHexBytes(cases[0]["seed"], 32));
  final cm = qrHexBytes(cases[0]["cm"], 48);
  final otherCm = qrHexBytes(cases[1]["cm"], 48);
  final genesis = QrNetwork.public("testnet").genesis;
  Uint8List? noHash(Uint8List _) => null;
  QrWalletLedger holder({QrPrivateCodes? codes, bool knows = true}) =>
      QrWalletLedger(keys: keys, codes: codes ?? QrPrivateCodes.fresh(birth: 0), genesisNote: cm, genesisValue: knows ? value : null);
  Map<String, dynamic> file(QrWalletLedger ledger) => _copy(QrWalletSync(ledger: ledger, genesis: genesis, hash: noHash, nowMs: () => BigInt.zero).toJson());
  QrWalletSync resume(Map<String, dynamic> j, {Uint8List? note, BigInt? worth}) =>
      QrWalletSync.resume(j, keys: keys, genesis: genesis, hash: noHash, nowMs: () => BigInt.zero, genesisNote: note, genesisValue: worth);

  test("a note is in a wallet file once: a file that lists it twice is refused", () {
    final j = _copy(holder().snapshot().toJson());
    expect(QrLedgerSnapshot.fromJson(_copy(j), keys), isNotNull);
    final notes = j["notes"] as List;
    notes.add(_copy(notes.single as Map));
    expect(() => QrLedgerSnapshot.fromJson(j, keys), _refused("qr_state_shape"));
  });

  test("a note at height 0 is the genesis note the network pins, and no other", () {
    final j = file(holder());
    expect(resume(_copy(j), note: cm, worth: value).ledger.notes.single.height, 0);
    expect(() => resume(_copy(j), note: otherCm, worth: value), _refused("qr_state_note"), reason: "the network pins another note");
    expect(() => resume(_copy(j)), _refused("qr_state_note"), reason: "a network with no genesis note has no note at height 0");
  });

  test("the size of the tree at the first anchor is always held, and a file without the anchor the next send needs is refused", () {
    final none = QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 0));
    expect((none.snapshot().toJson()["sizes"] as Map)["0"], 0, reason: "a chain with no genesis note starts with an empty tree");
    expect(none.spendable, BigInt.zero);
    expect((holder().snapshot().toJson()["sizes"] as Map)["0"], 1);
    // At height 9 the next send proves under the anchor at height 0.
    final j = _copy(holder().snapshot().toJson());
    j["height"] = 9;
    j["lockBook"] = _copy(QrLockBook(qrReserveRegtest).snapshot().toJson())..["height"] = 9;
    expect(QrLedgerSnapshot.fromJson(_copy(j), keys), isNotNull);
    (j["sizes"] as Map).remove("0");
    expect(() => QrLedgerSnapshot.fromJson(j, keys), _refused("qr_state_shape"));
  });

  test("a state the wallet may go back to holds the genesis note as the ledger does", () {
    // The file's ledger holds the note; a kept earlier state that lacks it would lose the note
    // for good on a reorg, since no block delivers it.
    final sync = QrWalletSync(ledger: holder(), genesis: genesis, hash: noHash, nowMs: () => BigInt.zero);
    final j = _copy(sync.toJson());
    final without = _copy(holder(knows: false).snapshot().toJson());
    (j["snaps"] as Map)["0"] = without;
    expect(() => resume(j, note: cm, worth: value), _refused("qr_state_shape"));
    final with_ = _copy(sync.toJson());
    (with_["snaps"] as Map)["0"] = _copy(holder().snapshot().toJson());
    expect(resume(with_, note: cm, worth: value).ledger.notes, hasLength(1));
  });

  test("the holder's file from before the note is read again with its private codes and its mined shares kept", () {
    final codes = QrPrivateCodes.fresh(birth: 0);
    final made = codes.make(keys, height: 0);
    final before = holder(codes: codes, knows: false);
    final tag = qrClaimKeyTag(qrClaimKeySecret(keys.sk));
    final secret = Uint8List(32)..[0] = 9;
    final commitment = qrShareCommit(tag, secret);
    before.importMinedShares("${jsonEncode({"s": qrHexOf(secret), "commitment": qrHexOf(commitment)})}\n");
    final old = file(before);
    expect(() => resume(_copy(old), note: cm, worth: value), _refused("qr_state_genesis"));

    final again = qrStartLedger(keys: keys, restored: false, genesisNote: cm, genesisValue: value, saved: _copy(old), again: "qr_state_genesis");
    expect(again.height, 0, reason: "the chain is read from the start");
    expect(again.notes.single.height, 0, reason: "with the genesis note known");
    expect(again.codes.scanSlots(5), contains(made.slot), reason: "the private code the user made is still tried");
    expect(again.shareSecret(commitment), isNotNull, reason: "the share brought in by hand is still held");

    // A file in an old form (here: no lock book) is refused whole, and still the user's own:
    // the codes and the shares are kept, each checked for itself.
    final codes2 = QrPrivateCodes.fresh(birth: 0);
    final made2 = codes2.make(keys, height: 7);
    final late_ = holder(codes: codes2)..importMinedShares("${jsonEncode({"s": qrHexOf(secret), "commitment": qrHexOf(commitment)})}\n");
    final oldForm = file(late_);
    (oldForm["ledger"] as Map)["height"] = 3;
    expect(() => resume(_copy(oldForm), note: cm, worth: value), _refused("qr_state_shape"));
    final same = qrStartLedger(keys: keys, restored: false, genesisNote: cm, genesisValue: value, saved: _copy(oldForm), again: "qr_state_shape");
    expect(same.codes.scanSlots(1), contains(made2.slot), reason: "every key is tried from the wallet's first block, whenever its code was made");
    expect(same.codes.list(keys).single.slot, made2.slot, reason: "the code the user made is still listed");
    expect(same.shareSecret(commitment), isNotNull);

    // A file of another chain (the network started again): the codes are the seed's, so the
    // made ones are kept and tried from the wallet's first block on the new chain; the shares
    // were mined on the old chain and are not carried.
    final other = qrStartLedger(keys: keys, restored: false, genesisNote: cm, genesisValue: value, saved: _copy(oldForm), again: "qr_state_chain");
    expect(other.codes.scanSlots(0), contains(made2.slot));
    expect(other.codes.list(keys).single.slot, made2.slot, reason: "the list of made codes is kept");
    expect(other.shareSecret(commitment), isNull);

    // A share in the file that is not this wallet's is left out; the rest are kept.
    final mixed = _copy(oldForm);
    ((mixed["ledger"] as Map)["shares"] as List).add({"commitment": "ab" * 48, "nullifier": "cd" * 48, "secret": "01" * 32});
    final sifted = qrStartLedger(keys: keys, restored: false, genesisNote: cm, genesisValue: value, saved: mixed, again: "qr_state_shape");
    expect(sifted.shareSecret(commitment), isNotNull);
    expect(sifted.shareSecret(qrHexBytes("ab" * 48, 48)), isNull);

    // A file whose record cannot be read gives a plain start, not a failure.
    final bent = _copy(old)
      ..["codes"] = "zz"
      ..["ledger"] = 7;
    final safe = qrStartLedger(keys: keys, restored: true, genesisNote: cm, genesisValue: value, saved: bent, again: "qr_state_genesis");
    expect(safe.codes.scanSlots(5), hasLength(9), reason: "a restored wallet tries every slot");
    expect(safe.shareSecret(commitment), isNull);

    final src = File("lib/qr/qr_open_wallet.dart").readAsStringSync();
    expect(RegExp(r"ledger: qrStartLedger\(").allMatches(src).length, 1, reason: "the wallet starts its read with that ledger");
  });
}
