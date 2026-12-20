// A token's balance is made from real QUILL notes only (R167; R09 sections 1 and 2.7; C-519,
// CoS C-1207): the launchpad shows QrWalletLedger.spendableOf(tag), the unspent notes this wallet
// opened from the chain whose commitment H(cm, value || asset || owner tag || rho || r) carries
// that 48-byte asset tag, held by the newest anchor, as Spendable is for SHE. No stub note, no
// fixed nullifier, no painted figure. Over the shared vector chain crypto/vectors/qr_wallet_claim.json
// (real sealed deliveries, real commitments and nullifiers), read block by block from a stand-in
// node. The launch chain takes no token notes yet (R10), so the token figure here is 0, and a
// note relabelled to a token's tag in the wallet file is refused, since its commitment binds the
// asset.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as c;
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_header_check.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_launchpad.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/qr/qr_wallet_sync.dart';
import 'package:shear_wallet/qr/qr_wire.dart';

Uint8List _sha(Uint8List header) => Uint8List.fromList(c.sha256.convert(header).bytes);

class _Node implements QrWalletSource, QrWalletSubmitter {
  _Node(this.blocks, this.start);
  final List<Map<String, dynamic>> blocks;
  final BigInt start;
  int get tip => blocks.length;

  int _end(int from) => from + qrWalletRange - 1 < tip ? from + qrWalletRange - 1 : tip;
  @override
  Future<QrWalletStatus> hello() async => QrWalletStatus(tip, qrWalletRange, start);
  @override
  Future<List<Uint8List>> headers(int from) async => [for (var h = from; h <= _end(from); h++) qrHexBytes(blocks[h - 1]['header'])];
  @override
  Future<List<QrWalletBlock>> scan(int from) async =>
      [for (var h = from; h <= _end(from); h++) QrWalletBlock(h, qrWireDecode(qrHexBytes(blocks[h - 1]['served'])), null)];
  @override
  Future<QrSubmitAnswer> submit(Map<String, Object?> item) async => const QrSubmitAnswer(false, 'test');
  @override
  void close([String reason = 'done']) {}
}

void main() {
  final skip = Platform.environment['SHEAR_QR_WALLET_LIB'] == null ? 'needs the wallet native library (SHEAR_QR_WALLET_LIB)' : null;
  final v = jsonDecode(File('../crypto/vectors/qr_wallet_claim.json').readAsStringSync()) as Map<String, dynamic>;
  final blocks = [...(v['blocks'] as List).cast<Map<String, dynamic>>(), ...(v['after'] as List).cast<Map<String, dynamic>>()];
  final g = v['genesis'] as Map<String, dynamic>;
  final genesis = QrChainPoint(id: qrHexBytes(g['id']), height: g['height'] as int, bits: g['bits'] as int, timeMs: BigInt.parse(g['timeMs'] as String));
  final keys = QrWalletKeys.fromSeed(qrHexBytes(v['seed']));
  BigInt now() => BigInt.parse('9000000000000');

  test('the token figure is the sum of real opened notes under its tag; SHE notes never count as a token', () async {
    final ledger = QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 0));
    final ctl = QrWalletController(
      sync: QrWalletSync(ledger: ledger, genesis: genesis, hash: _sha, nowMs: now),
      nodes: () => [const QrNodeAddress('seed-a', 30604)],
      connect: (_) async => _Node(blocks, genesis.timeMs),
      save: (_) async {},
    );
    await ctl.round();
    expect(ctl.phase, QrWalletPhase.atTip);
    final she = ctl.sync.ledger.spendable;
    expect(she > BigInt.zero, isTrue, reason: 'the vector chain pays this wallet');
    expect(ctl.sync.ledger.spendableOf(qrSheAsset), she);
    // Every note the wallet holds was opened from the chain and is the one its fields commit to.
    for (final n in ctl.sync.ledger.notes) {
      expect(qrNoteCommit(value: n.value, asset: n.asset, addr: qrOwnerTag(keys.nk, n.d), rho: n.rho, r: n.r), n.cm);
      expect(n.nf, qrNullifier(keys.nk, n.rho));
    }

    final s = qrCreatorSecret(qrCreatorPhrase(Uint8List(32)..fillRange(0, 32, 7)));
    final tag = qrTokenTag(qrTokenFingerprint(s, 'GOLD'), 'GOLD');
    expect(ctl.sync.ledger.spendableOf(tag), BigInt.zero, reason: 'no token note on the chain: nothing shown, nothing painted');

    // Relabel one of the wallet's SHE notes to the token's tag in the wallet file: refused, the
    // commitment binds the asset, so a token figure can never be made of a SHE note.
    final saved = jsonDecode(jsonEncode(ctl.sync.toJson())) as Map<String, dynamic>;
    final notes = ((saved['ledger'] as Map)['notes'] as List).cast<Map<String, dynamic>>();
    expect(notes, isNotEmpty);
    notes.first['asset'] = qrHexOf(tag);
    expect(
      () => QrWalletSync.resume(saved, keys: keys, genesis: genesis, hash: _sha, nowMs: now),
      throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'qr_state_note')),
    );
    ctl.dispose();
  }, skip: skip);
}
